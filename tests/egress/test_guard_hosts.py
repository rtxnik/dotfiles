"""Local-only tests for the emitted hosts updater; never calls Docker."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

BASE = Path(__file__).resolve().parents[2] / "dot_config/workspaces/profiles/proxy"
GUARD = (BASE / "guard-runtime.sh").read_text()
HELPERS = GUARD.split("# BEGIN managed hosts helpers", 1)[1].split("# END managed hosts helpers", 1)[0]
BEGIN = "# BEGIN ws-egress managed hosts"
END = "# END ws-egress managed hosts"


def shell(body, env=None):
    return subprocess.run(["bash", "-c", "set -euo pipefail\n" + HELPERS + "\n" + body],
                          env={**os.environ, **(env or {})}, text=True, capture_output=True)


def render(mapping):
    result = shell('host_map=$TEST_MAP; render_hosts_update', {"TEST_MAP": mapping})
    assert result.returncode == 0, result.stderr
    return result.stdout


def update(path, mapping):
    return subprocess.run(["sh", "-eu", "-c", render(mapping), "hosts-test", str(path)],
                          text=True, capture_output=True)


def main():
    with tempfile.TemporaryDirectory(prefix="hosts-test-") as temporary:
        root = Path(temporary)
        path = root / "hosts"
        original = ("# keep api in this comment\n127.0.0.1\tlocalhost\n::1 localhost ip6-localhost\n"
                    "10.20.30.40 user-alias # explicit user override\n\n")
        path.write_text(original)
        inode = path.stat().st_ino
        mapping = "172.28.0.3 api user-alias\n172.28.0.5 vibrant_kirch\n172.28.0.2 dev-proxy"
        result = update(path, mapping)
        assert result.returncode == 0, result.stderr
        first = path.read_text()
        assert first.startswith(original), first
        assert path.stat().st_ino == inode, "hosts bind inode must not be replaced"
        block = first.split(BEGIN)[1].split(END)[0]
        assert "172.28.0.3 api\n" in block and "user-alias" not in block
        assert "172.28.0.5 vibrant_kirch\n" in block
        assert update(path, mapping).returncode == 0
        assert path.read_text() == first, "repeat must be idempotent"
        renamed = mapping.replace("vibrant_kirch", "renamed_workspace")
        assert update(path, renamed).returncode == 0
        assert path.read_text().startswith(original)
        assert "vibrant_kirch" not in path.read_text()
        assert path.read_text().count(BEGIN) == path.read_text().count(END) == 1
        malformed = original + BEGIN + "\n172.28.0.9 stale\n"
        path.write_text(malformed)
        assert update(path, mapping).returncode != 0
        assert path.read_text() == malformed, "malformed block must not damage original"
        link = root / "symlink-hosts"
        link.symlink_to(path)
        assert update(link, mapping).returncode != 0
        assert path.read_text() == malformed
        print("PASS: original lines, comments/user overrides, inode, repeat, rename, malformed block, symlink")

    with tempfile.TemporaryDirectory(prefix="guard-route-test-") as temporary:
        root = Path(temporary)
        request = shell('host_map=""; PROXY_IP=172.28.0.2; build_exec_request; printf "%s" "$route_request"')
        assert request.returncode == 0, request.stderr
        fixture = root / "resolv.conf"
        command = json.loads(request.stdout)["Cmd"]
        command[-1] = command[-1].replace("/etc/resolv.conf", str(fixture))
        envoy = root / "ip"
        envoy.write_text("""#!/bin/sh
case "$*" in
  '-4 route show default') cat "$TEST_ROUTE" ;;
  '-4 route flush exact 0.0.0.0/0'|'-4 route replace default via 172.28.0.2')
    printf '%s\n' "$*" >> "$TEST_LOG" ;;
  *) exit 99 ;;
esac
""")
        envoy.chmod(0o700)
        route, calls = root / "route", root / "exec.log"
        environment = dict(os.environ, PATH=str(root) + ":" + os.defpath,
                           TEST_ROUTE=str(route), TEST_LOG=str(calls))
        fixture.write_text("nameserver 127.0.0.11\n")
        route.write_text("default via 172.28.0.1 dev eth0 metric 10\ndefault via 172.28.0.2 dev eth0\n")
        subprocess.run(command, cwd=root, env=environment, check=True, timeout=5)
        assert calls.read_text().splitlines() == ["-4 route flush exact 0.0.0.0/0", "-4 route replace default via 172.28.0.2"]
        assert fixture.read_text() == "nameserver 1.1.1.1\n"
        calls.write_text("")
        route.write_text("default via 172.28.0.2 dev eth0\n")
        subprocess.run(command, cwd=root, env=environment, check=True, timeout=5)
        assert calls.read_text() == ""
        print("PASS: extra default route removed, resolver restored, stable routes left alone")

    network_id = "a" * 64
    target_id = "b" * 64
    proxy_id = "c" * 64
    def source(cid, name, ip, names):
        return {"Id": cid, "Name": "/" + name, "State": {"Running": True},
                "NetworkSettings": {"Networks": {"ws-proxy": {
                    "NetworkID": network_id, "IPAddress": ip,
                    "DNSNames": names, "Aliases": None}}}}
    sources = {f"/containers/{target_id}/json": source(target_id, "vibrant_kirch", "172.28.0.5", ["vibrant_kirch", "safe-alias", "bad\nname"]),
               "/containers/dev-proxy/json": source(proxy_id, "dev-proxy", "172.28.0.2", ["dev-proxy"])}
    members = {target_id: {"IPv4Address": "172.28.0.5/16"}, proxy_id: {"IPv4Address": "172.28.0.2/16"}}
    env = {"TEST_SOURCES": json.dumps(sources), "TEST_MEMBERS": json.dumps(members),
           "TEST_TARGETS": json.dumps([sources[f"/containers/{target_id}/json"]])}
    setup = f'''network_id={network_id}
targets=({target_id})
target_records=$TEST_TARGETS
PROXY_CONTAINER=dev-proxy
PROXY_IP=172.28.0.2
network_members=$TEST_MEMBERS
log() {{ printf '%s\\n' "$*" >&2; }}
api_get() {{ jq -cer --arg key "$1" '.[$key]' <<< "$TEST_SOURCES"; }}
build_host_map
printf '%s\\n' "$host_map"
'''
    result = shell(setup, env)
    assert result.returncode == 0, result.stderr
    assert "172.28.0.5 safe-alias vibrant_kirch" in result.stdout, result.stdout
    assert "bad" not in result.stdout and "dev-proxy" in result.stdout
    members[target_id]["IPv4Address"] = "172.28.0.99/16"
    bad = shell(setup, {**env, "TEST_MEMBERS": json.dumps(members)})
    assert bad.returncode == 0, bad.stderr
    assert "172.28.0.5" not in bad.stdout, "mismatched workspace must be omitted"
    assert "172.28.0.2 dev-proxy" in bad.stdout, "one stale workspace must not break other mappings"
    removed = shell(setup, {**env, "TEST_TARGETS": "[]"})
    assert removed.returncode == 0, removed.stderr
    assert "vibrant_kirch" not in removed.stdout and "dev-proxy" in removed.stdout
    print("PASS: current-source mapping, aliases, unsafe-name exclusion, stale/removed source isolation")


if __name__ == "__main__":
    main()
