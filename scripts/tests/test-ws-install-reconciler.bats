#!/usr/bin/env bats
# The ws install script is a state reconciler: it must no-op silently when the
# installed binary is healthy and current, keep a healthy binary when the
# latest-check is unreachable (fail-open on the check), refuse an installer
# whose bytes differ from the reviewed script (the trust root must
# not float with the "latest" channel), and repair a missing binary end-to-end.
# All network access goes through the WS_API_URL / WS_RAW_BASE seams (file://).

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SCRIPT="${REPO_ROOT}/.chezmoiscripts/run_after_install-ws.sh.tmpl"
PUBKEY="RWS9SKDBxXVQRL27p1aOVmdoSffl83dqJqKtnwDO6IqEMpdoRf+AMDGL"

setup() {
  H="${BATS_TEST_TMPDIR}/home"; mkdir -p "$H/.local/bin"
  API="${BATS_TEST_TMPDIR}/api.json"
  RAW="${BATS_TEST_TMPDIR}/raw"
  STUB="${BATS_TEST_TMPDIR}/stub"; mkdir -p "$STUB"
  printf '#!/bin/sh\nexit 0\n' > "${STUB}/minisign"; chmod +x "${STUB}/minisign"
}

mk_ws() { # $1 = version the fake binary reports
  printf '#!/bin/sh\necho "ws %s"\n' "$1" > "$H/.local/bin/ws"
  chmod +x "$H/.local/bin/ws"
}

@test "runs every apply (run_after_, not run_onchange_) and pins no version" {
  [ -f "$SCRIPT" ]
  [ ! -f "${REPO_ROOT}/.chezmoiscripts/run_onchange_after_install-ws.sh.tmpl" ]
  run grep -E '^WS_VERSION="v[0-9]' "$SCRIPT"
  [ "$status" -ne 0 ]
}

@test "healthy and current: silent no-op, binary untouched" {
  mk_ws 9.9.9
  printf '{"tag_name": "v9.9.9"}\n' > "$API"
  before=$(ls -i "$H/.local/bin/ws" | awk '{print $1}')
  run env HOME="$H" WS_API_URL="file://${API}" sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  after=$(ls -i "$H/.local/bin/ws" | awk '{print $1}')
  [ "$before" = "$after" ]
}

@test "latest unreachable + healthy binary: fail-open keep with warning" {
  mk_ws 9.9.9
  run env HOME="$H" WS_API_URL="file://${BATS_TEST_TMPDIR}/nonexistent.json" sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"keeping installed ws 9.9.9"* ]]
}

@test "latest unreachable + no working binary: fails with actionable message" {
  run env HOME="$H" WS_API_URL="file://${BATS_TEST_TMPDIR}/nonexistent.json" sh "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"WS_PIN"* ]]
}

@test "WS_PIN overrides the latest channel entirely" {
  mk_ws 9.9.9
  run env HOME="$H" WS_PIN=v9.9.9 WS_API_URL="file://${BATS_TEST_TMPDIR}/nonexistent.json" sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "different installer bytes are refused even with the expected release key" {
  mk_ws 9.9.9
  printf '{"tag_name": "v9.9.10"}\n' > "$API"
  mkdir -p "${RAW}/v9.9.10/scripts"
  printf '#!/bin/sh\nRELEASE_PUBKEY="%s"\n' "$PUBKEY" > "${RAW}/v9.9.10/scripts/install.sh"
  run env HOME="$H" PATH="${STUB}:${PATH}" WS_API_URL="file://${API}" WS_RAW_BASE="file://${RAW}" sh "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"installer checksum mismatch"* ]]
}

# Give the offline test its own reviewed installer and pin.
fixture_installer() {
  printf '{"tag_name": "v9.9.10"}\n' > "$API"
  mkdir -p "${RAW}/v9.9.10/scripts"
  cat > "${RAW}/v9.9.10/scripts/install.sh" <<EOF
#!/bin/sh
RELEASE_PUBKEY="${PUBKEY}"
mkdir -p "\${HOME}/.local/bin"
printf '#!/bin/sh\necho "ws 9.9.10"\n' > "\${HOME}/.local/bin/ws"
chmod +x "\${HOME}/.local/bin/ws"
EOF
  digest=$(shasum -a 256 "${RAW}/v9.9.10/scripts/install.sh" | cut -d' ' -f1)
  sed "s/^INSTALLER_SHA256=.*/INSTALLER_SHA256=$digest/" "$SCRIPT" > "$BATS_TEST_TMPDIR/hook"
  SCRIPT="$BATS_TEST_TMPDIR/hook"
}

@test "missing binary: installs via the pinned installer with macOS shasum fallback" {
  fixture_installer
  for tool in curl awk sed head shasum mktemp rm sh mkdir chmod; do
    ln -s "$(command -v "$tool")" "$STUB/$tool"
  done
  run env HOME="$H" PATH="${STUB}" WS_API_URL="file://${API}" WS_RAW_BASE="file://${RAW}" sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ws 9.9.10 verified"* ]]
}

@test "broken binary (executes but reports nothing) triggers reinstall" {
  printf '#!/bin/sh\nexit 137\n' > "$H/.local/bin/ws"; chmod +x "$H/.local/bin/ws"
  fixture_installer
  run env HOME="$H" PATH="${STUB}:${PATH}" WS_API_URL="file://${API}" WS_RAW_BASE="file://${RAW}" sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"installing ws v9.9.10 (no working binary"* ]]
  [[ "$output" == *"ws 9.9.10 verified"* ]]
}

# A host with sudo and pacman, and neither apt-get nor brew, as Arch.
arch_host() { # $1 = what the fake pacman does
  fixture_installer
  rm "$STUB/minisign"
  for tool in curl awk sed head shasum mktemp rm sh mkdir chmod cp; do
    ln -s "$(command -v "$tool")" "$STUB/$tool"
  done
  printf '#!/bin/sh\nexec "$@"\n' > "$STUB/sudo"
  printf '#!/bin/sh\necho "pacman $*"\n%s\n' "$1" > "$STUB/pacman"
  chmod +x "$STUB/sudo" "$STUB/pacman"
}

@test "no minisign on Arch: installs it with pacman, then ws" {
  arch_host "cp '$STUB/sudo' '$STUB/minisign'"
  run env HOME="$H" PATH="${STUB}" WS_API_URL="file://${API}" WS_RAW_BASE="file://${RAW}" sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pacman -S --needed --noconfirm minisign"* ]]
  [[ "$output" == *"ws 9.9.10 verified"* ]]
}

@test "pacman cannot install minisign: stops and names the system upgrade" {
  arch_host "exit 1"
  run env HOME="$H" PATH="${STUB}" WS_API_URL="file://${API}" WS_RAW_BASE="file://${RAW}" sh "$SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" == *"sudo pacman -Syu"* ]]
  [ ! -e "$H/.local/bin/ws" ]
}
