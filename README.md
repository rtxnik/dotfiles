# Dotfiles

Personal dotfiles managed with [chezmoi](https://www.chezmoi.io/).

## Quick Start

```bash
(
  set -eu
  installer=$(mktemp)
  trap 'rm -f "$installer"' EXIT
  curl --proto '=https' --proto-redir '=https' -fsSL https://get.chezmoi.io -o "$installer"
  sh "$installer" init --apply --branch stable git@github.com:rtxnik/dotfiles.git
)
```

Every machine applies the branch `stable`, which moves only with a release:
a change merged into `main` reaches no machine before the owner releases it
([changes/README.md](changes/README.md)). A machine set up from `main` switches
its chezmoi source to `stable` on its next `chezmoi update`, if that checkout
is clean and pushed, and applies `stable` from the update after that. Otherwise,
such as with local changes, commits not on `origin`, or no network, it stays on
`main` and prints why; once that is resolved, the next `chezmoi update` switches
it. A source on another branch also prints how many released commits it lacks,
and one on `stable` warns when it carries local changes or commits. A source outside `~/.local/share/chezmoi` is left alone; switch it by hand:
`git -C <source> fetch origin stable && git -C <source> switch --track -c stable origin/stable`.

## What's Included

| Component | Description |
|-----------|-------------|
| **zsh** | Shell config with pure prompt, vi-mode, fzf integration |
| **neovim** | LazyVim-based setup with Zettelkasten workflow |
| **tmux** | Minimal config with gruvbox theme |
| **alacritty** | Terminal with UbuntuMono Nerd Font |
| **mise** | Runtime version management |
| **devcontainers** | Pre-configured dev environments via `ws` manager |

## Structure

```
.
├── dot_config/
│   ├── alacritty/      # Terminal emulator
│   ├── mise/           # Tool versions
│   ├── nvim/           # Neovim (LazyVim)
│   ├── xray/           # Proxy config example
│   └── workspaces/     # Devcontainer profiles + shared scripts
├── scripts/
│   ├── core/           # Shell utilities
│   └── dev/            # Development helpers
└── setup               # Bootstrap script
```

## Devcontainer Workspaces

The `ws` CLI manages DevPod workspaces with profile-based devcontainers
and an optional transparent VLESS proxy.

```bash
ws new myproject go --proxy   # create workspace with proxy networking
ws new myproject              # auto-detect profile from project files
ws profile create custom      # generate a new profile interactively
ws start myproject
ws ssh myproject
```

Profiles: `default`, `devops`, `go`, `k8s`, `python`, `rust`, `web`.
See [workspaces/README.md](dot_config/workspaces/README.md) for full
command reference, proxy setup, and profile creation guide.

## Requirements

- macOS (arm64) or Linux
- SSH key for GitHub
- On macOS, install mise (for example, `brew install mise`) before running setup.

DevPod skips repository files and other projects' profiles when applying dotfiles.
The migration removes matching copies of tracked files. Edited files, unknown paths
and old files no longer in the checkout stay in place for manual review.
