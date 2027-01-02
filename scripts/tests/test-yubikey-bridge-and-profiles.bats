#!/usr/bin/env bats
# Gate for the macOS yubikey-agent Docker bridge, shared PC/SC scdaemon config,
# and devcontainer profile mounts / postStartCommand invariants.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
PLIST="$REPO_ROOT/private_Library/LaunchAgents/private_com.rtxnik.yubikey-agent-docker-bridge.plist"
SCDAEMON="$REPO_ROOT/private_dot_gnupg/private_scdaemon.conf"
HOOK="$REPO_ROOT/.chezmoiscripts/run_onchange_after_macos-yubikey-agent-bridge.sh.tmpl"
PROFILES="$REPO_ROOT/dot_config/workspaces/profiles"

setup() {
  # Never discover or launch the real user's GPG agent in legacy fixtures.
  export GPG_AGENT_SOCKET="${BATS_TEST_TMPDIR}/missing-gpg-agent.sock"
}

cz() {
  local host="$1"
  shift
  local h="${BATS_TEST_TMPDIR}/home"
  mkdir -p "$h"
  printf 'data:\n  host: "%s"\n' "$host" > "${BATS_TEST_TMPDIR}/chezmoi.yaml"
  XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/cache" chezmoi --source "$REPO_ROOT" --destination "$h" \
    --config "${BATS_TEST_TMPDIR}/chezmoi.yaml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --no-tty "$@"
}

plist_cmd() {
  python3 -c 'import plistlib, sys; d = plistlib.load(open(sys.argv[1], "rb")); print(d["ProgramArguments"][2])' "$PLIST"
}

@test "yubikey_bridge_plist_is_valid_xml_and_runs_at_load" {
  run python3 -c '
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
assert d["Label"] == "com.rtxnik.yubikey-agent-docker-bridge"
assert d["RunAtLoad"] is True
assert d["ProgramArguments"][:2] == ["/bin/sh", "-c"]
assert d["ProgramArguments"][2]
' "$PLIST"
  [ "$status" -eq 0 ]
}

@test "yubikey_bridge_plist_symlinks_launchd_sock_to_yubikey_agent_and_is_idempotent" {
  cmd="$(plist_cmd)"
  prefix="${BATS_TEST_TMPDIR}/brew"
  sockdir="${BATS_TEST_TMPDIR}/launchd"
  mkdir -p "$prefix/bin" "$prefix/var/run" "$sockdir"
  printf '#!/bin/sh\nexit 0\n' > "$prefix/bin/yubikey-agent"
  chmod +x "$prefix/bin/yubikey-agent"
  touch "$sockdir/Listeners"

  run env YUBIKEY_AGENT_PREFIXES="$prefix" SSH_AUTH_SOCK="$sockdir/Listeners" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ -L "$sockdir/Listeners" ]
  [ "$(readlink "$sockdir/Listeners")" = "$prefix/var/run/yubikey-agent.sock" ]

  # Re-running against the existing symlink is idempotent.
  run env YUBIKEY_AGENT_PREFIXES="$prefix" SSH_AUTH_SOCK="$sockdir/Listeners" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ "$(readlink "$sockdir/Listeners")" = "$prefix/var/run/yubikey-agent.sock" ]
}

@test "yubikey_bridge_plist_skips_when_agent_missing_or_self_target" {
  cmd="$(plist_cmd)"
  prefix="${BATS_TEST_TMPDIR}/brew"
  sockdir="${BATS_TEST_TMPDIR}/launchd"
  mkdir -p "$prefix/bin" "$prefix/var/run" "$sockdir"
  touch "$sockdir/Listeners"

  # Without yubikey-agent installed, the system socket is untouched.
  run env YUBIKEY_AGENT_PREFIXES="$prefix" SSH_AUTH_SOCK="$sockdir/Listeners" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ ! -L "$sockdir/Listeners" ]

  # If SSH_AUTH_SOCK already equals the yubikey-agent socket and no launchd
  # Listeners socket matches, never self-symlink it.
  printf '#!/bin/sh\nexit 0\n' > "$prefix/bin/yubikey-agent"
  chmod +x "$prefix/bin/yubikey-agent"
  sock="$prefix/var/run/yubikey-agent.sock"
  touch "$sock"
  run env YUBIKEY_AGENT_PREFIXES="$prefix" YUBIKEY_LAUNCHD_GLOB="${BATS_TEST_TMPDIR}/none/*/Listeners" SSH_AUTH_SOCK="$sock" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ ! -L "$sock" ]

  # Empty SSH_AUTH_SOCK with no matching launchd socket or missing parent dir exits cleanly.
  run env YUBIKEY_AGENT_PREFIXES="$prefix" YUBIKEY_LAUNCHD_GLOB="${BATS_TEST_TMPDIR}/none/*/Listeners" SSH_AUTH_SOCK="" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  run env YUBIKEY_AGENT_PREFIXES="$prefix" YUBIKEY_LAUNCHD_GLOB="${BATS_TEST_TMPDIR}/none/*/Listeners" SSH_AUTH_SOCK="${BATS_TEST_TMPDIR}/no-such-dir/Listeners" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
}

@test "yubikey_bridge_plist_falls_back_to_launchd_glob_when_env_empty" {
  cmd="$(plist_cmd)"
  prefix="${BATS_TEST_TMPDIR}/brew"
  ld="${BATS_TEST_TMPDIR}/var-run/com.apple.launchd.TEST123"
  mkdir -p "$prefix/bin" "$prefix/var/run" "$ld"
  printf '#!/bin/sh\nexit 0\n' > "$prefix/bin/yubikey-agent"
  chmod +x "$prefix/bin/yubikey-agent"
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' "$ld/Listeners"

  run env YUBIKEY_AGENT_PREFIXES="$prefix" \
    YUBIKEY_LAUNCHD_GLOB="${BATS_TEST_TMPDIR}/var-run/com.apple.launchd.*/Listeners ${BATS_TEST_TMPDIR}/missing/*/Listeners" \
    SSH_AUTH_SOCK="" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ -L "$ld/Listeners" ]
  [ "$(readlink "$ld/Listeners")" = "$prefix/var/run/yubikey-agent.sock" ]

  # Re-running against the existing (even dangling) symlink updates it cleanly.
  run env YUBIKEY_AGENT_PREFIXES="$prefix" \
    YUBIKEY_LAUNCHD_GLOB="${BATS_TEST_TMPDIR}/var-run/com.apple.launchd.*/Listeners" \
    SSH_AUTH_SOCK="" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ "$(readlink "$ld/Listeners")" = "$prefix/var/run/yubikey-agent.sock" ]
}

@test "bridge_prefers_owned_gpg_socket_and_keeps_real_socket_intact" {
  local cmd prefix sock target
  cmd="$(plist_cmd)"
  prefix="${BATS_TEST_TMPDIR}/brew"
  sock="${BATS_TEST_TMPDIR}/gpg.sock"
  target="${BATS_TEST_TMPDIR}/Listeners"
  mkdir -p "$prefix/bin" "$prefix/var/run"
  printf '#!/bin/sh\nexit 0\n' > "$prefix/bin/yubikey-agent"
  chmod +x "$prefix/bin/yubikey-agent"
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' "$sock"
  touch "$target"

  run env GPG_AGENT_SOCKET="$sock" YUBIKEY_AGENT_PREFIXES="$prefix" SSH_AUTH_SOCK="$target" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ "$(readlink "$target")" = "$sock" ]
  [ -S "$sock" ]
  [ ! -L "$sock" ]

  run env GPG_AGENT_SOCKET="$sock" YUBIKEY_AGENT_PREFIXES="$prefix" SSH_AUTH_SOCK="$target" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ "$(readlink "$target")" = "$sock" ]
  [ ! -L "$sock" ]
}

@test "bridge_starts_gpg_agent_when_socket_is_absent_at_login" {
  local cmd prefix sock target log
  cmd="$(plist_cmd)"
  prefix="${BATS_TEST_TMPDIR}/gpg-prefix"
  sock="${BATS_TEST_TMPDIR}/boot-gpg.sock"
  target="${BATS_TEST_TMPDIR}/Listeners"
  log="${BATS_TEST_TMPDIR}/gpg-calls"
  mkdir -p "$prefix/bin"
  cat > "$prefix/bin/gpgconf" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_GPG_LOG"
case "$*" in
  '--launch gpg-agent')
    python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' "$TEST_GPG_SOCKET" ;;
  '--list-dirs agent-ssh-socket') printf '%s\n' "$TEST_GPG_SOCKET" ;;
  *) exit 99 ;;
esac
STUB
  chmod +x "$prefix/bin/gpgconf"
  touch "$target"
  [ ! -e "$sock" ]

  run env -u GPG_AGENT_SOCKET GPG_AGENT_PREFIXES="$prefix" TEST_GPG_SOCKET="$sock" TEST_GPG_LOG="$log" \
    YUBIKEY_AGENT_PREFIXES="${BATS_TEST_TMPDIR}/missing" SSH_AUTH_SOCK="$target" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ -S "$sock" ]
  [ "$(readlink "$target")" = "$sock" ]
  [ "$(cat "$log")" = $'--launch gpg-agent\n--list-dirs agent-ssh-socket' ]
}

@test "bridge_refuses_self_target_and_unowned_target_directory" {
  local cmd sock
  cmd="$(plist_cmd)"
  sock="${BATS_TEST_TMPDIR}/gpg.sock"
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' "$sock"

  run env GPG_AGENT_SOCKET="$sock" SSH_AUTH_SOCK="$sock" YUBIKEY_LAUNCHD_GLOB="${BATS_TEST_TMPDIR}/none/*/Listeners" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ -S "$sock" ]
  [ ! -L "$sock" ]

  # An alternate spelling still denotes the real socket and must not replace it.
  run env GPG_AGENT_SOCKET="$sock" SSH_AUTH_SOCK="${BATS_TEST_TMPDIR}/./gpg.sock" /bin/sh -c "$cmd"
  [ "$status" -eq 0 ]
  [ -S "$sock" ]
  [ ! -L "$sock" ]

  if [ -d /var/empty ] && [ ! -O /var/empty ]; then
    run env GPG_AGENT_SOCKET="$sock" SSH_AUTH_SOCK=/var/empty/ws-agent-test-Listeners /bin/sh -c "$cmd"
    [ "$status" -eq 0 ]
    [ ! -e /var/empty/ws-agent-test-Listeners ]
  fi
}

@test "scdaemon_conf_enables_shared_pcsc_without_ccid_lock" {
  run grep -Fx "disable-ccid" "$SCDAEMON"
  [ "$status" -eq 0 ]
  run grep -Fx "pcsc-shared" "$SCDAEMON"
  [ "$status" -eq 0 ]
}

@test "macos_bridge_hook_renders_only_on_macos_and_is_valid_bash" {
  # Newer chezmoi types .chezmoi.destDir as chezmoi.AbsPath, which joinPath rejects.
  run grep -E '\{\{[^}]*joinPath[^}]*\.chezmoi\.destDir' "$HOOK"
  [ "$status" -ne 0 ]
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  for host in devpod linux-other ios; do
    cz "$host" execute-template < "$HOOK" > "${BATS_TEST_TMPDIR}/out" 2>/dev/null
    [ ! -s "${BATS_TEST_TMPDIR}/out" ]
  done
  cz macos execute-template < "$HOOK" > "${BATS_TEST_TMPDIR}/macos.sh" 2>/dev/null
  [ -s "${BATS_TEST_TMPDIR}/macos.sh" ]
  run bash -n "${BATS_TEST_TMPDIR}/macos.sh"
  [ "$status" -eq 0 ]
  if command -v shellcheck >/dev/null 2>&1; then
    run shellcheck --severity=warning "${BATS_TEST_TMPDIR}/macos.sh"
    [ "$status" -eq 0 ]
  fi

  # Execute rendered hook with mocked gpgconf + launchctl against destDir.
  local stubs="${BATS_TEST_TMPDIR}/stubs" log="${BATS_TEST_TMPDIR}/calls.log"
  mkdir -p "$stubs" "${BATS_TEST_TMPDIR}/home/Library/LaunchAgents"
  : > "${BATS_TEST_TMPDIR}/home/Library/LaunchAgents/com.rtxnik.yubikey-agent-docker-bridge.plist"
  printf '#!/bin/sh\necho "gpgconf $*" >> "%s"\n' "$log" > "$stubs/gpgconf"
  printf '#!/bin/sh\necho "launchctl $*" >> "%s"\nexit "${MOCK_LAUNCHCTL_RC:-0}"\n' "$log" > "$stubs/launchctl"
  chmod +x "$stubs/gpgconf" "$stubs/launchctl"

  run env PATH="$stubs:$PATH" bash "${BATS_TEST_TMPDIR}/macos.sh"
  [ "$status" -eq 0 ]
  ! grep -q "gpgconf " "$log"
  grep -qE "^launchctl bootout gui/[0-9]+ .*/com\.rtxnik\.yubikey-agent-docker-bridge\.plist$" "$log"
  grep -qE "^launchctl bootstrap gui/[0-9]+ .*/com\.rtxnik\.yubikey-agent-docker-bridge\.plist$" "$log"

  run env PATH="$stubs:$PATH" MOCK_LAUNCHCTL_RC=1 bash "${BATS_TEST_TMPDIR}/macos.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN: could not bootstrap"* ]]
}

@test "chezmoiignore_keeps_macos_plumbing_off_other_hosts" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  for host in devpod linux-other ios; do
    run cz "$host" ignored
    [ "$status" -eq 0 ]
    grep -qxF "Library" <<<"$output"
    if [ "$host" != linux-other ]; then grep -qxF ".gnupg" <<<"$output"; fi
  done
  # A Linux machine gets the folder for gpg-agent, without the Mac's settings.
  run cz linux-other managed --include files,dirs --exclude externals
  [ "$status" -eq 0 ]
  [ "$(grep -F .gnupg <<<"$output")" = .gnupg ]
  run cz macos ignored
  [ "$status" -eq 0 ]
  ! grep -qxF "Library" <<<"$output"
  ! grep -qxF ".gnupg" <<<"$output"
}

@test "all_devcontainer_profiles_wake_memory_without_blocking" {
  local f cmd
  for f in "$PROFILES"/*/devcontainer.json; do
    run jq -e . "$f"
    [ "$status" -eq 0 ]
    cmd="$(jq -er '.postStartCommand' "$f")"
    [[ "$cmd" == *'agents-memory" wake </dev/null >/dev/null 2>&1 &'* ]]
    run sh -n -c "$cmd"
    [ "$status" -eq 0 ]
  done
  # synopra preserves its existing docker compose startup ahead of memory wake.
  run jq -er '.postStartCommand' "$PROFILES/synopra/devcontainer.json"
  [ "$status" -eq 0 ]
  [[ "$output" == *'docker compose -f docker-compose.dev.yml up -d'* ]]

  # Execute postStartCommand on a fresh home (no agents-memory) and with a stub.
  local fakehome="${BATS_TEST_TMPDIR}/fakehome" marker="${BATS_TEST_TMPDIR}/woke"
  mkdir -p "$fakehome/.local/bin"
  cmd="$(jq -er '.postStartCommand' "$PROFILES/web/devcontainer.json")"
  run env HOME="$fakehome" sh -c "$cmd"
  [ "$status" -eq 0 ]
  printf '#!/bin/sh\necho "$*" > "%s"\n' "$marker" > "$fakehome/.local/bin/agents-memory"
  chmod +x "$fakehome/.local/bin/agents-memory"
  run env HOME="$fakehome" sh -c "$cmd"
  [ "$status" -eq 0 ]
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$marker" ] && break; sleep 0.1; done
  [ "$(cat "$marker")" = "wake" ]
}

@test "profiles leave SSH agent mount selection to ws" {
  for f in "$PROFILES"/*/devcontainer.json; do
    jq -e '(.containerEnv | has("SSH_AUTH_SOCK") | not) and
      ([.mounts[]? | contains("/run/host-services/ssh-auth.sock")] | any | not)' "$f"
    ! grep -q 'chmod.*ssh-auth.sock' "$f"
  done
}
