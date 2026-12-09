"""Run the shared bootstrap against a temporary home and local tool stubs."""
from pathlib import Path
import shutil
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
        mise_dir = home / ".config/mise"
        mise_dir.mkdir(parents=True)
        base = '[tools]\nnode = "latest"\n'
        merged = '[tools]\nnode = "22"\ngo = "1.25"\n'
        profile = root / ".devcontainer/mise.toml"
        local_config = mise_dir / "config.local.toml"
        (mise_dir / "config.toml").write_text(base)
        if case in {"profile", "install-failure", "local-config", "legacy", "custom", "chromium"}:
            profile.parent.mkdir()
            profile.write_text(merged)
        if case == "chromium":
            hook = Path("profiles/synopra/post-create-synopra.sh")
            installed_hook = home / ".config/workspaces" / hook
            installed_hook.parent.mkdir(parents=True)
            shutil.copyfile(SCRIPT.parents[1] / hook, installed_hook)
        if case == "local-config":
            local_config.write_text("# operator config\n")
        if case in {"legacy", "custom"}:
            (source / "dot_config/mise").mkdir(parents=True)
            (source / "dot_config/mise/config.toml").write_text(base)
            (mise_dir / "config.toml").write_text(merged if case == "legacy" else '[tools]\npython="3.12"\n')
        if case != "fresh":
            (source / ".git").mkdir(parents=True)
        if case != "download":
            (home / ".local/bin/chezmoi").write_text('''#!/bin/sh
case "$1" in
    source-path) printf '%s\\n' "$TEST_SOURCE" ;;
    execute-template) exec "$TEST_CHEZMOI" "$@" ;;
    apply)
        [ "$2" = --force ] && [ "$3" = "$HOME/.config/mise/config.toml" ] || exit 99
        cp "$TEST_SOURCE/dot_config/mise/config.toml" "$3" ;;
    init|update)
        printf '%s\\n' "$*" >>"$TEST_CALLS"
        [ "$TEST_CASE" != "apply" ] || exit 61
        [ "$TEST_CASE" = "missing" ] && exit 0
        if [ "$TEST_CASE" = custom ]; then exit 62; fi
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
            "mise": '''case "$1" in
trust) [ "$2" = "$HOME/.config/mise/config.local.toml" ] ;;
install)
    echo install >>"$TEST_CALLS"
    [ "$TEST_CASE" != install-failure ] ;;
exec)
    [ "$*" = 'exec -- npx playwright install chromium' ] || exit 99
    echo chromium >>"$TEST_CALLS" ;;
*) exit 99 ;;
esac''',
        }
        for name, content in stubs.items():
            path = tools / name
            path.write_text(f"#!/bin/sh\n{content}\n")
            path.chmod(0o700)
        calls, login_shell = root / "calls", root / "login-shell"
        calls.touch()
        login_shell.write_text("/bin/bash\n")
        env = {"HOME": str(home), "PATH": f"{tools}:/usr/bin:/bin",
               "WORKSPACE_PROFILE": "synopra" if case == "chromium" else "",
               "TEST_CASE": case, "TEST_SOURCE": str(source), "TEST_CALLS": str(calls),
               "TEST_SHELL": str(login_shell), "TMPDIR": str(root),
               "TEST_CHEZMOI": shutil.which("chezmoi") or ""}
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
        if case in {"profile", "legacy", "install-failure"}:
            assert local_config.read_text() == profile.read_text()
            profile.write_text('[tools]\nnode = "unused"\n')
            assert local_config.read_text() == merged
            assert (mise_dir / "config.toml").read_text() == base
        if case == "legacy":
            backup, = mise_dir.glob("config.toml.pre-workspace.*")
            assert backup.read_text() == merged and backup.stat().st_mode & 0o077 == 0
        if case == "custom":
            assert (mise_dir / "config.toml").read_text() == '[tools]\npython="3.12"\n'
            assert not list(mise_dir.glob("config.toml.pre-workspace.*"))
        if case == "local-config":
            assert local_config.read_text() == "# operator config\n"
        print("PASS", case)


if __name__ == "__main__":
    run_case("fresh", True, "init --apply --branch stable https://github.com/rtxnik/dotfiles.git")
    run_case("existing", True, "update")
    run_case("download", False, "curl")
    run_case("apply", False, "update")
    run_case("missing", False, "update", "did not install .zshenv")
    run_case("mode", False, "update", "executable devpod-ssh-agent")
    run_case("shell", False, "chsh", "did not switch to Zsh")
    run_case("profile", True, "install")
    run_case("install-failure", False, "install")
    run_case("local-config", False, "update", "Move your existing")
    run_case("chromium", True, "chromium")
    if shutil.which("chezmoi"):
        run_case("legacy", True, "install")
        run_case("custom", False, "update")
