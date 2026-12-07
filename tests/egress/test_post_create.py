"""Run the shared bootstrap against a temporary home and local tool stubs."""
from pathlib import Path
import os
import subprocess
import tempfile

SCRIPT = Path(__file__).resolve().parents[2] / "dot_config/workspaces/shared/post-create.sh"


def run_case(case, expected_ok, expected_call, expected_error=""):
    with tempfile.TemporaryDirectory(prefix="ws-post-create-") as temp:
        root = Path(temp)
        home, tools, source = root / "home", root / "bin", root / "source"
        tools.mkdir()
        (home / ".local/bin").mkdir(parents=True)
        (home / ".zsh/pure").mkdir(parents=True)
        if case != "fresh":
            (source / ".git").mkdir(parents=True)
        if case != "download":
            (home / ".local/bin/chezmoi").write_text('''#!/bin/sh
case "$1" in
    source-path) printf '%s\\n' "$TEST_SOURCE" ;;
    init|update)
        printf '%s\\n' "$1" >>"$TEST_CALLS"
        [ "$TEST_CASE" != "apply" ] || exit 61
        [ "$TEST_CASE" = "missing" ] && exit 0
        : >"$HOME/.zshenv"
        printf '#!/bin/sh\\nexit 0\\n' >"$HOME/.local/bin/devpod-ssh-agent"
        if [ "$TEST_CASE" != mode ]; then chmod 755 "$HOME/.local/bin/devpod-ssh-agent"; fi
        ;;
    *) exit 99 ;;
esac
''')
            (home / ".local/bin/chezmoi").chmod(0o700)
        stubs = {
            "getent": '''printf 'fixture:x:1000:1000::/unused:%s\\n' "$(cat "$TEST_SHELL")"''',
            "sudo": '''[ "$1" = chsh ] && [ "$2" = -s ] || exit 99
printf 'chsh\\n' >>"$TEST_CALLS"
[ "$TEST_CASE" = shell ] || printf '%s\\n' "$3" >"$TEST_SHELL"''',
            "zsh": "exit 99",
            "ssh-add": "exit 99",
            "curl": 'printf "curl\\n" >>"$TEST_CALLS"; exit 60',
            "git": "exit 99",
            "mise": "exit 99",
        }
        for name, content in stubs.items():
            path = tools / name
            path.write_text(f"#!/bin/sh\n{content}\n")
            path.chmod(0o700)
        calls, login_shell = root / "calls", root / "login-shell"
        calls.touch()
        login_shell.write_text("/bin/bash\n")
        env = {"HOME": str(home), "PATH": f"{tools}:/usr/bin:/bin", "WORKSPACE_PROFILE": "",
               "TEST_CASE": case, "TEST_SOURCE": str(source), "TEST_CALLS": str(calls),
               "TEST_SHELL": str(login_shell), "TMPDIR": str(root)}
        # The PATH excludes any external installer or the developer's commands.
        result = subprocess.run(["bash", SCRIPT], env=env, cwd=root,
                                text=True, capture_output=True, timeout=10)
        assert (result.returncode == 0) == expected_ok, (case, result)
        assert expected_call in calls.read_text(), (case, calls.read_text())
        assert expected_error in result.stdout + result.stderr, (case, result)
        assert ("Setup complete" in result.stdout) == expected_ok, (case, result)
        check = subprocess.run(["bash", SCRIPT, "--check"], env=env, cwd=root,
                               text=True, capture_output=True, timeout=3)
        assert (check.returncode == 0) == expected_ok, (case, check)
        assert not list(root.glob("tmp.*")), "installer cleanup failed"
        print("PASS", case)


if __name__ == "__main__":
    run_case("fresh", True, "init")
    run_case("existing", True, "update")
    run_case("download", False, "curl")
    run_case("apply", False, "update")
    run_case("missing", False, "update", "did not install .zshenv")
    run_case("mode", False, "update", "executable devpod-ssh-agent")
    run_case("shell", False, "chsh", "did not switch to Zsh")
