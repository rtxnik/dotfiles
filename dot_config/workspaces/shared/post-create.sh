#!/usr/bin/env bash
# =============================================================================
# Post-create setup (shared across all profiles)
# ws-post-create-contract: 1
# =============================================================================

set -euo pipefail

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$1"; }

setup_state="$HOME/.local/state/ws/setup-complete"
setup_identity=$(stat -c '%d:%i' /etc/hostname)
if [[ ${1:-} == --check ]]; then
    if [[ -f "$setup_state" && $(<"$setup_state") == "$setup_identity" &&
          -r "$HOME/.zshenv" && -x "$HOME/.local/bin/devpod-ssh-agent" ]]; then
        exit 0
    fi
    log 'Setup is incomplete. Check the initial postCreate output before rerunning it.'
    exit 1
fi
rm -f -- "$setup_state"

log "Starting environment setup"

export PATH="$HOME/.local/bin:$PATH"
export DEVPOD=1

install_chezmoi() (
    umask 077
    local installer
    installer=$(mktemp)
    trap 'rm -f -- "$installer"' EXIT
    curl -fsSL https://get.chezmoi.io -o "$installer"
    mkdir -p "$HOME/.local/bin"
    sh "$installer" -b "$HOME/.local/bin"
)

for dependency in zsh ssh-add timeout; do
    command -v "$dependency" >/dev/null || { log "Missing required tool: $dependency"; exit 1; }
done
timeout --signal=KILL 1s true
zsh_path=$(command -v zsh)
login_user=$(id -un)
login_shell() { getent passwd "$login_user" | cut -d: -f7; }
if [[ $(readlink -f -- "$(login_shell)") != "$(readlink -f -- "$zsh_path")" ]]; then
    sudo chsh -s "$zsh_path" "$login_user"
fi
if [[ $(readlink -f -- "$(login_shell)") != "$(readlink -f -- "$zsh_path")" ]]; then
    log "The login shell for $login_user did not switch to Zsh"
    exit 1
fi

if ! command -v chezmoi &>/dev/null; then
    log "Installing chezmoi"
    install_chezmoi
fi
workspace_mise="$PWD/.devcontainer/mise.toml"
mise_dir="$HOME/.config/mise"
global_config="$mise_dir/config.toml"
profile_config="$mise_dir/config.local.toml"
profile_snapshot="${setup_state%/*}/profile-mise.toml"
source_dir=$(chezmoi source-path)
# Old versions wrote the merged profile over the chezmoi target. Restore only
# a recognized merge, keeping a private copy (including any local comments).
base_config="$source_dir/dot_config/mise/config.toml"
if [[ -f "$base_config" && -f "$workspace_mise" && -f "$global_config" &&
      ! -L "$global_config" ]] && ! cmp -s "$base_config" "$global_config"; then
    legacy_merge=$(WS_BASE="$base_config" WS_PROFILE="$workspace_mise" WS_GLOBAL="$global_config" \
        chezmoi execute-template '
        {{- $base := output "cat" (env "WS_BASE") | fromToml -}}
        {{- $profile := output "cat" (env "WS_PROFILE") | fromToml -}}
        {{- $installed := output "cat" (env "WS_GLOBAL") | fromToml -}}
        {{- deepEqual (mustMergeOverwrite $base $profile) $installed -}}')
    if [[ "$legacy_merge" == true ]]; then
        backup=$(mktemp "$mise_dir/config.toml.pre-workspace.XXXXXX")
        cat "$global_config" >"$backup"
        log "Saved previous merged mise config to $backup"
        chezmoi apply --force "$global_config"
    fi
fi
if [[ -e "$source_dir/.git" ]]; then
    log "Updating dotfiles"
    chezmoi update --apply
else
    log "Applying dotfiles"
    chezmoi init --apply --branch stable https://github.com/rtxnik/dotfiles.git
fi
if [[ ! -r "$HOME/.zshenv" || ! -x "$HOME/.local/bin/devpod-ssh-agent" ]]; then
    log "Dotfiles setup did not install .zshenv and the executable devpod-ssh-agent"
    exit 1
fi

if [[ ! -d "$HOME/.zsh/pure" ]]; then
    log "Installing pure prompt"
    mkdir -p "$HOME/.zsh"
    git clone --depth=1 https://github.com/sindresorhus/pure.git "$HOME/.zsh/pure"
fi

if [[ -f "$workspace_mise" ]]; then
    if [[ ( -e "$profile_config" || -L "$profile_config" ) &&
          $(readlink -- "$profile_config") != "$profile_snapshot" ]]; then
        log "Move your existing $profile_config before linking the workspace profile"
        exit 1
    fi
    mkdir -p "$mise_dir" "${profile_snapshot%/*}"
    # Later edits to the project must not change a global config until setup runs again.
    snapshot_tmp=$(mktemp "${profile_snapshot}.XXXXXX")
    trap 'rm -f -- "$snapshot_tmp"' EXIT
    cp -- "$workspace_mise" "$snapshot_tmp"
    mv -- "$snapshot_tmp" "$profile_snapshot"
    if [[ ! -L "$profile_config" ]]; then
        ln -s -- "$profile_snapshot" "$profile_config"
    fi
    mise trust "$profile_config"
elif [[ -L "$profile_config" && "$(readlink -- "$profile_config")" == "$profile_snapshot" ]]; then
    rm -- "$profile_config"
fi
mise install --yes

# Run profile-specific post-create script if available.
if [[ -n "${WORKSPACE_PROFILE:-}" ]]; then
    profile_script="$HOME/.config/workspaces/profiles/$WORKSPACE_PROFILE/post-create-$WORKSPACE_PROFILE.sh"
    if [[ -f "$profile_script" ]]; then
        log "Running $WORKSPACE_PROFILE profile setup"
        bash "$profile_script"
    fi
fi

mkdir -p -- "$(dirname -- "$setup_state")"
(umask 077; printf '%s\n' "$setup_identity" >"$setup_state")
log "Setup complete"
