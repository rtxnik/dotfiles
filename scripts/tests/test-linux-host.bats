#!/usr/bin/env bats
# The shell and the terminal work on a Linux machine as on the Mac, and a container gets neither
# the terminal's theme nor the vault command.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

# cz <host> <chezmoi args...> : chezmoi on this repository with that host's
# data, kept away from the real home, config, state and cache.
cz() {
  local host="$1"
  shift
  printf 'data:\n  host: "%s"\n' "$host" > "${BATS_TEST_TMPDIR}/chezmoi.yaml"
  XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/cache" chezmoi --source "$REPO_ROOT" \
    --destination "${BATS_TEST_TMPDIR}/home" \
    --config "${BATS_TEST_TMPDIR}/chezmoi.yaml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --no-tty "$@"
}

@test "the Alacritty theme reaches the Mac and a Linux machine, not a container" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  for host in macos linux-other; do
    [[ "$(cz "$host" execute-template < "$REPO_ROOT/.chezmoiexternals/shell.toml.tmpl")" == *alacritty-theme* ]]
  done
  for host in devpod ios; do
    out="$(cz "$host" execute-template < "$REPO_ROOT/.chezmoiexternals/shell.toml.tmpl")"
    [[ "$out" == *pure.git* ]]
    [[ "$out" != *alacritty-theme* ]] || return 1
  done
}

@test "the Alacritty font looks the same size on the Mac and on Linux" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  template="$REPO_ROOT/dot_config/alacritty/alacritty.toml.tmpl"
  cz macos execute-template < "$template" | grep -qx 'size = 28'
  for host in linux-other devpod; do
    cz "$host" execute-template < "$template" | grep -qx 'size = 21'
  done
}

@test "vault is defined on a machine and not in a container" {
  # The sections read below hold its only definition.
  [ "$(grep -c 'vault()' "$REPO_ROOT/dot_zshrc")" -eq 1 ]
  marker="${BATS_TEST_TMPDIR}/dockerenv"
  stubs="${BATS_TEST_TMPDIR}/stubs"
  mkdir "$stubs"
  printf '#!/bin/sh\n' | tee "$stubs/gpgconf" > "$stubs/gpg-connect-agent"
  chmod +x "$stubs"/*
  sed "s|/\.dockerenv|$marker|" "$REPO_ROOT/dot_zshrc" |
    sed -n '/^# SSH \/ GPG/,/^# Environment/p; /^# Aliases/,/^# Completion/p' > "${BATS_TEST_TMPDIR}/zshrc"
  has_vault() { # <os> [VAR=value]
    local os="$1"
    shift
    env -u REMOTE_CONTAINERS -u CODESPACES -u DEVCONTAINER_TYPE -u DEVPOD PATH="$stubs:$PATH" "$@" \
      bash -c 'OSTYPE=$2; . "$1" >/dev/null 2>&1; declare -F vault' _ "${BATS_TEST_TMPDIR}/zshrc" "$os"
  }
  has_vault darwin24
  has_vault linux-gnu
  for name in REMOTE_CONTAINERS CODESPACES DEVCONTAINER_TYPE DEVPOD; do
    run has_vault linux-gnu "$name=1"
    [ "$status" -ne 0 ] || { echo "defined with $name"; return 1; }
  done
  touch "$marker"
  run has_vault linux-gnu
  [ "$status" -ne 0 ]
}

@test "autosuggestions load from the Homebrew, Debian and Arch paths" {
  for dir in /opt/homebrew/share/zsh-autosuggestions /usr/share/zsh-autosuggestions \
    /usr/share/zsh/plugins/zsh-autosuggestions; do
    root="${BATS_TEST_TMPDIR}/root${dir//\//-}"
    mkdir -p "$root$dir"
    echo 'echo loaded' > "$root$dir/zsh-autosuggestions.zsh"
    sed -n '/^# Autosuggestions/,$p' "$REPO_ROOT/dot_zshrc" |
      sed "s| /opt/| $root/opt/|; s| /usr/| $root/usr/|" > "$root/zshrc"
    run bash "$root/zshrc"
    [ "$output" = loaded ] || { echo "not loaded from $dir"; return 1; }
  done
}
