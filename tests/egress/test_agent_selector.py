"""Local socket/command fixtures; no real ssh-agent, keys, Docker or network.

The production Docker socket path is replaced in a temporary script copy only.
The timeout fixture enforces the same hard two-second bound and checks arguments.
"""
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "dot_local/bin/executable_devpod-ssh-agent"
SHIM = ROOT / "dot_zshenv"
SOURCE = HELPER.read_text()


def executable(path, text):
    path.write_text(text)
    path.chmod(0o700)


def agent(rc=0, out="", err="", sleep=0):
    return dict(rc=rc, out=out, err=err, sleep=sleep)


KEY_A = "256 SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA comment A (ECDSA)\n"
KEY_B = "256 SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB comment B (ED25519)\n"
EMPTY = agent(1, "The agent has no identities.\n")
REFUSED = agent(1, err="error fetching identities: agent refused operation\n")


def main():
    live_sockets = []
    # Match the numeric directory name used by DevPod's Go SSH forwarder.
    forwarded_dir = Path("/tmp") / ("auth-agent" + str(time.time_ns()))
    forwarded_dir.mkdir(mode=0o700)
    try:
        with tempfile.TemporaryDirectory(prefix="agent-selector-") as temporary:
            root = Path(temporary)
            stubs = root / "bin"
            stubs.mkdir()
            docker = str(root / "docker.sock")
            other = str(root / "other.sock")
            forwarded = str(forwarded_dir / "listener.sock")
            for path in [docker, other, forwarded]:
                sock = socket.socket(socket.AF_UNIX)
                sock.bind(path)
                live_sockets.append(sock)
            fixture = root / "fixture.json"
            query_log = root / "queries.jsonl"
            helper = root / "selector"
            assert SOURCE.count("/run/host-services/ssh-auth.sock") == 1
            executable(helper, SOURCE.replace("/run/host-services/ssh-auth.sock", docker))
            executable(stubs / "ssh-add", f"#!{sys.executable}\n" + r'''
import json, os, sys, time
assert sys.argv[1:] == ["-E", "sha256", "-l"]
assert os.environ["LC_ALL"] == "C"
path = os.environ["SSH_AUTH_SOCK"]
with open(os.environ["QUERY_LOG"], "a") as stream:
    stream.write(json.dumps(path) + "\n")
with open(os.environ["FIXTURE"]) as stream:
    data = json.load(stream)[path]
time.sleep(data["sleep"])
sys.stdout.write(data["out"])
sys.stderr.write(data["err"])
sys.exit(data["rc"])
''')
            executable(stubs / "timeout", f"#!{sys.executable}\n" + r'''
import subprocess, sys
assert sys.argv[1:3] == ["--signal=KILL", "2s"]
child = subprocess.Popen(sys.argv[3:])
try:
    sys.exit(child.wait(timeout=2))
except subprocess.TimeoutExpired:
    child.kill()
    child.wait()
    sys.exit(137)
''')
            environment = dict(os.environ, PATH=str(stubs) + ":/usr/bin:/bin",
                               FIXTURE=str(fixture), QUERY_LOG=str(query_log), TMPDIR=str(root))
            checks = 0

            def check(name, current, responses, expected, queries=None, max_seconds=None):
                nonlocal checks
                fixture.write_text(json.dumps(responses))
                query_log.write_text("")
                started = time.monotonic()
                result = subprocess.run([str(helper)], env=dict(environment, SSH_AUTH_SOCK=current),
                                        text=True, capture_output=True, timeout=5)
                elapsed = time.monotonic() - started
                assert result.stdout == (expected + "\n" if expected else ""), (name, result)
                assert result.returncode == (0 if expected else 1), (name, result)
                assert result.stderr == "", (name, result.stderr)
                assert not list(root.glob("devpod-ssh-agent.*")), (name, "temporary data leaked")
                if queries is not None:
                    actual = [json.loads(line) for line in query_log.read_text().splitlines()]
                    assert actual == queries, (name, actual)
                if max_seconds is not None:
                    assert elapsed < max_seconds, (name, elapsed)
                checks += 1

            check("unset current", "", {docker: agent(out=KEY_A)}, docker, [docker])
            check("missing current", str(root / "missing.sock"), {docker: agent(out=KEY_A)}, docker)
            check("refused current", other, {other: REFUSED, docker: agent(out=KEY_A)}, docker)
            check("dead current", other, {other: agent(2, err="could not open connection"), docker: EMPTY}, docker)
            check("empty current preserved", forwarded, {forwarded: EMPTY}, forwarded, [forwarded])
            check("persistent current preserved", other, {other: agent(out=KEY_A)}, other, [other])
            check("stable current preserved", docker, {docker: agent(out=KEY_A)}, docker, [docker])
            check("equal temporary agent", forwarded,
                  {forwarded: agent(out=KEY_A + KEY_B),
                   docker: agent(out=KEY_B.replace("comment B", "new comment") + KEY_A + KEY_A)}, docker)
            check("different temporary agent", forwarded,
                  {forwarded: agent(out=KEY_B), docker: agent(out=KEY_A)}, forwarded)
            check("empty Docker is different", forwarded,
                  {forwarded: agent(out=KEY_A), docker: EMPTY}, forwarded)
            check("refused Docker", forwarded,
                  {forwarded: agent(out=KEY_A), docker: REFUSED}, forwarded)
            check("both unavailable", other, {other: REFUSED, docker: REFUSED}, None)
            check("malformed current", other,
                  {other: agent(out="unparseable output\n"), docker: agent(out=KEY_A)}, docker)
            check("malformed Docker", forwarded,
                  {forwarded: agent(out=KEY_A), docker: agent(out="unparseable output\n")}, forwarded)
            check("current timeout", other,
                  {other: agent(out=KEY_A, sleep=10), docker: agent(out=KEY_A)}, docker, max_seconds=3)
            check("Docker timeout", forwarded,
                  {forwarded: agent(out=KEY_A), docker: agent(out=KEY_A, sleep=10)}, forwarded, max_seconds=3)

            check("both hung", other, {other: agent(sleep=10), docker: agent(sleep=10)},
                  None, [other, docker], max_seconds=5)
            if "--startup" not in sys.argv:
                print(f"PASS: {checks} selector cases, including both hung agents")
                return
            # Let chezmoi install only the two real source files, without scripts,
            # externals or access to the operator's chezmoi config or state.
            home = root / "home"
            (home / ".local/bin").mkdir(parents=True)
            cz_config = root / "chezmoi.yaml"
            cz_config.write_text('data:\n  host: "devpod"\n')
            subprocess.run(["chezmoi", "--source", str(ROOT), "--destination", str(home),
                            "--config", str(cz_config), "--persistent-state", str(root / "state"),
                            "apply", "--exclude=scripts,externals", str(home / ".zshenv"),
                            str(home / ".local/bin/devpod-ssh-agent")],
                           env=dict(environment, PATH=os.environ["PATH"], HOME=str(home),
                                    XDG_CACHE_HOME=str(root / "cache")), check=True)
            shim = home / ".zshenv"
            installed_helper = home / ".local/bin/devpod-ssh-agent"
            assert shim.read_text() == SHIM.read_text()
            assert os.access(installed_helper, os.X_OK)
            assert installed_helper.read_text() == SOURCE
            # Simulate Docker's marker only within the fixture, even if the
            # test runner itself already lives inside a Docker container.
            shim.write_text(shim.read_text().replace("/.dockerenv", str(root / "docker-marker")))
            executable(installed_helper, "#!/bin/sh\n"
                       'printf "called\\n" >>"$SHIM_LOG"\n'
                       '[ "$SHIM_FAIL" = 0 ] || exit 1\n'
                       'printf "%s\\n" "$SHIM_SOCKET"\n')
            shim_log = root / "shim-log"
            zsh = shutil.which("zsh")
            assert zsh, "zsh is required to exercise the actual startup shim"
            shim_environment = dict(environment, HOME=str(home), ZDOTDIR=str(home),
                                    SHIM_LOG=str(shim_log),
                                    SHIM_SOCKET=docker, SHIM_FAIL="0", SSH_AUTH_SOCK=other)
            for marker in ["DEVPOD", "DEVCONTAINER_TYPE", "REMOTE_CONTAINERS", "CODESPACES"]:
                shim_environment.pop(marker, None)

            def check_shim(name, changes, expected, called):
                nonlocal checks
                shim_log.write_text("")
                result = subprocess.run([zsh, "-c", 'printf "%s\\n" "${SSH_AUTH_SOCK-}"'],
                                        env=dict(shim_environment, **changes), text=True, capture_output=True)
                assert result.returncode == 0 and result.stdout == expected + "\n", (name, result)
                assert result.stderr == "", (name, result.stderr)
                assert bool(shim_log.read_text()) == called, name
                checks += 1

            check_shim("outside container", {}, other, False)
            check_shim("inside DevPod", {"DEVPOD": "1"}, docker, True)
            check_shim("failed selection", {"DEVPOD": "1", "SHIM_FAIL": "1"}, other, True)
            check_shim("invalid selected path", {"DEVPOD": "1", "SHIM_SOCKET": "/not/a/socket"}, other, True)
            (root / "docker-marker").touch()
            check_shim("Docker marker", {}, docker, True)
            # Use the installed selector in the ordinary Zsh startup as well.
            executable(installed_helper, SOURCE.replace("/run/host-services/ssh-auth.sock", docker))
            fixture.write_text(json.dumps({other: REFUSED, docker: EMPTY}))
            result = subprocess.run([zsh, "-c", 'printf "%s\\n" "$SSH_AUTH_SOCK"'],
                                    env=shim_environment, text=True, capture_output=True, timeout=5)
            assert (result.returncode, result.stdout, result.stderr) == (0, docker + "\n", "")
            checks += 1
            # The interactive config must not overwrite the selected socket
            # or start GPG when /.dockerenv is the only container indicator.
            zshrc = (ROOT / "dot_zshrc").read_text()
            ssh_block = zshrc.split("# SSH / GPG", 1)[1].split("# Environment", 1)[0]
            (home / ".zshrc").write_text("# SSH / GPG" + ssh_block.replace(
                "/.dockerenv", str(root / "docker-marker")))
            executable(stubs / "gpgconf", "#!/bin/sh\nprintf 'called\\n' >>\"$SHIM_LOG\"\nexit 99\n")
            executable(stubs / "gpg-connect-agent", "#!/bin/sh\nprintf 'called\\n' >>\"$SHIM_LOG\"\nexit 99\n")
            shim_log.write_text("")
            result = subprocess.run([zsh, "-i", "-c", 'printf "%s\\n" "$SSH_AUTH_SOCK"'],
                                    env=shim_environment, text=True, capture_output=True, timeout=5)
            assert (result.returncode, result.stdout, shim_log.read_text()) == (0, docker + "\n", ""), result
            checks += 1
            print(f"PASS: {checks} selector/shim cases; hard probe timeouts; no identity output or leftover files")
    finally:
        for sock in live_sockets:
            sock.close()
        shutil.rmtree(forwarded_dir)


if __name__ == "__main__":
    main()
