#!/usr/bin/env bats
# The shell and the terminal work on a Linux machine as on the Mac, and a container gets neither
# the terminal's theme nor the vault command.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

# render <host> <template>: the template as chezmoi renders it for that host.
render() {
  printf 'data:\n  host: "%s"\n' "$1" > "${BATS_TEST_TMPDIR}/chezmoi.yaml"
  XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/cache" chezmoi --source "$REPO_ROOT" \
    --destination "${BATS_TEST_TMPDIR}/home" \
    --config "${BATS_TEST_TMPDIR}/chezmoi.yaml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --no-tty \
    execute-template < "${REPO_ROOT}/$2"
}

@test "the Alacritty theme reaches the Mac and a Linux machine, not a container" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  for host in macos linux-other; do
    [[ "$(render "$host" .chezmoiexternals/shell.toml.tmpl)" == *alacritty-theme* ]]
  done
  for host in devpod ios; do
    out="$(render "$host" .chezmoiexternals/shell.toml.tmpl)"
    [[ "$out" == *pure.git* ]]
    [[ "$out" != *alacritty-theme* ]] || return 1
  done
}

@test "the Alacritty font looks the same size on the Mac and on Linux" {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  render macos dot_config/alacritty/alacritty.toml.tmpl | grep -qx 'size = 28'
  render linux-other dot_config/alacritty/alacritty.toml.tmpl | grep -qx 'size = 21'
}

@test "vault is defined on a machine and not in a container" {
  marker="${BATS_TEST_TMPDIR}/dockerenv"
  stubs="${BATS_TEST_TMPDIR}/stubs"
  mkdir "$stubs"
  printf '#!/bin/sh\n' | tee "$stubs/gpgconf" > "$stubs/gpg-connect-agent"
  chmod +x "$stubs"/*
  sed "s|/\.dockerenv|$marker|" "$REPO_ROOT/dot_zshrc" |
    sed -n '/^# SSH \/ GPG/,/^# Environment/p; /^# Aliases/,/^# Completion/p' > "${BATS_TEST_TMPDIR}/zshrc"
  has_vault() {
    env -u REMOTE_CONTAINERS -u CODESPACES -u DEVCONTAINER_TYPE -u DEVPOD PATH="$stubs:$PATH" "$@" \
      bash -c '. "$1" >/dev/null 2>&1; declare -F vault' _ "${BATS_TEST_TMPDIR}/zshrc"
  }
  has_vault
  run has_vault DEVPOD=1
  [ "$status" -ne 0 ]
  touch "$marker"
  run has_vault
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
