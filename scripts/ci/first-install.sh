#!/usr/bin/env bash
# The first install on a clean machine, for the Install workflow: runs `setup` from this checkout as
# the owner would, then checks that a second apply changes nothing and that the shell and the tools
# work. It installs into HOME, so it refuses to run outside CI.
set -euo pipefail
[[ -n ${CI:-} ]] || { echo "only for CI: this installs into HOME" >&2; exit 2; }

fail() { printf '::error::%s\n' "$*"; exit 1; }
# A new login shell, without what the runner's environment adds. fzf's setup puts back zsh's line
# editor, and without a terminal zsh refuses it: that complaint is dropped.
login_zsh() {
    {
        env -i HOME="$HOME" USER="$USER" TERM=xterm-256color PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
            zsh -lic "$1" 2>&1 >&3 | sed "/can't change option: zle/d" >&2
    } 3>&1
}

# `setup` clones the branch stable over SSH: serve it this checkout instead.
repo=$(cd -- "$(dirname -- "$0")/../.." && pwd)
remote=$(mktemp -d)/dotfiles.git
git init --quiet --bare "$remote"
git -C "$repo" push --quiet "$remote" HEAD:refs/heads/stable
git config --global "url.file://$remote.insteadOf" git@github.com:rtxnik/dotfiles.git

# Runners share their addresses, so GitHub often refuses them the anonymous lookup of the latest ws.
WS_PIN=$(curl -fsSL --retry 3 -H "Authorization: Bearer $GITHUB_TOKEN" \
    https://api.github.com/repos/rtxnik/workspace-cli/releases/latest |
    sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
export WS_PIN

echo "::group::setup"
"$repo/setup"
echo "::endgroup::"

export PATH="$HOME/.local/bin:$PATH"
changes=$(chezmoi apply --verbose --exclude scripts)
[[ -z $changes ]] || fail "a second apply still changes files: $changes"
chezmoi apply

errors=$(login_zsh true 2>&1 >/dev/null) || fail "zsh does not start: $errors"
[[ -z $errors ]] || fail "zsh starts with errors: $errors"
for tool in ws nvim rg lsd bat fzf fd node usage chezmoi; do
    version=$(login_zsh "$tool --version" 2>&1) || fail "$tool does not run: $version"
    printf '%s: %s\n' "$tool" "${version%%$'\n'*}"
done
[[ $(login_zsh 'whence -w vault') == 'vault: function' ]] || fail "vault is not defined"
[[ -f $HOME/.config/alacritty/themes/themes/gruvbox_dark.toml ]] || fail "no Alacritty theme"
echo "The first install works."
