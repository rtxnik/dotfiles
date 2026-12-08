"""Exercise the startup gate locally; no Docker or network access."""
import os
from pathlib import Path
import subprocess
import tempfile

BASE = Path(__file__).resolve().parents[2] / "dot_config/workspaces/shared"
READINESS = (BASE / "network-ready.sh").read_text()


def run_case(name, route, resolvers, *, mode="primary", dns_ok=True):
    with tempfile.TemporaryDirectory(prefix="ws-readiness-") as temporary:
        root = Path(temporary)
        (root / "bin").mkdir()
        (root / "route").write_text(route)
        (root / "resolv.conf").write_text(resolvers)
        scripts = {
            "ip": '#!/bin/sh\ncat "$TEST_GATE_ROOT/route"\n',
            "getent": '#!/bin/sh\necho called >> "$TEST_GATE_ROOT/dns-called"\nexit "$TEST_GATE_DNS_STATUS"\n',
            "timeout": '#!/bin/sh\nshift 2\nexec "$@"\n',
        }
        for binary, content in scripts.items():
            path = root / "bin" / binary
            path.write_text(content)
            path.chmod(0o755)
        script = root / "network-ready.sh"
        script.write_text(READINESS.replace("/etc/resolv.conf", str(root / "resolv.conf")))
        environment = dict(os.environ, PATH=str(root / "bin") + ":" + os.environ["PATH"],
                           TEST_GATE_ROOT=str(root), TEST_GATE_DNS_STATUS="0" if dns_ok else "1",
                           WS_EGRESS_WAIT_TIMEOUT="1")
        result = subprocess.run(["bash", "-c", 'bash "$1" "$2" && printf "SETUP_STARTED\\n"',
                                 "readiness-test", str(script), mode], cwd=root, env=environment,
                                capture_output=True, text=True, timeout=5)
        called_dns = (root / "dns-called").exists()
        expected_gateway = {"primary": "172.28.0.2", "residential": "172.30.0.2"}[mode]
        expected = (route == f"default via {expected_gateway} dev eth0\n" and
                    resolvers == "nameserver 1.1.1.1\n" and dns_ok)
        assert (result.returncode == 0) == expected, (name, result.stdout, result.stderr)
        assert ("SETUP_STARTED" in result.stdout) == expected, name
        if not expected and ("172.28.0.1" in route or "127.0.0.11" in resolvers):
            assert not called_dns, (name, "must not query DNS before route/resolver readiness")
        print("PASS", name)


if __name__ == "__main__":
    good_route = "default via 172.28.0.2 dev eth0\n"
    good_resolver = "nameserver 1.1.1.1\n"
    run_case("ready proxy proceeds", good_route, good_resolver)
    run_case("ready residential proceeds", "default via 172.30.0.2 dev eth0\n",
             good_resolver, mode="residential")
    run_case("primary route rejected in residential", good_route, good_resolver, mode="residential")
    run_case("wrong route blocks setup", "default via 172.28.0.1 dev eth0\n", good_resolver)
    run_case("second default blocks setup", good_route + "default via 172.28.0.1 dev eth0 metric 1\n", good_resolver)
    run_case("Docker resolver blocks setup", good_route, "nameserver 127.0.0.11\n")
    run_case("secondary resolver blocks setup", good_route, good_resolver + "nameserver 127.0.0.11\n")
    run_case("unavailable DNS blocks setup", good_route, good_resolver, dns_ok=False)
