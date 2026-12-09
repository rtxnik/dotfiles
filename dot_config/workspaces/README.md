# Workspace Profiles

Devcontainer profiles for [devpod](https://devpod.sh/).

## Usage

```bash
ws new myproject k8s          # create workspace
ws new main-net go --proxy   # create workspace with isolated primary networking
ws new home-net go --proxy-residential
ws start myproject            # start
ws ssh myproject              # SSH into (renames tmux window)
ws code myproject             # open in VS Code
ws stop myproject             # stop
ws delete myproject           # delete
```

## Profiles

| Profile | Included Tools |
|---------|---------------|
| `default` | jq, yq, fzf, ripgrep, fd, bat, lsd, delta |
| `devops` | opentofu, ansible, k9s + network utilities |
| `go` | go, golangci-lint, node (lts), jq, yq, fzf, ripgrep, fd |
| `k8s` | kubectl, helm, k9s, kind, stern, flux, argocd |
| `python` | python, uv, ruff, jq, yq, fzf, ripgrep, fd |
| `rust` | rust, cargo-binstall, jq, yq, fzf, ripgrep, fd |
| `spatial` | python 3.12 (pinned), uv, ruff, pandoc, typst, node (lts), pnpm, jq, yq, fzf, ripgrep, fd + cairo/OpenCV system libraries and Cyrillic fonts |
| `web` | node (lts), bun, deno, pnpm |
| `meta` | go, golangci-lint, goreleaser, node (lts), pnpm, neovim, bats, shellcheck, shfmt, tmux, git-lfs |

## Auto-detect

When creating a workspace without specifying a profile, `ws new` scans
the current directory for project markers and suggests a matching profile:

```bash
ws new myproject              # auto-detects profile from cwd
ws detect ~/projects/myapp    # check which profile would be detected
```

| Marker file | Detected profile |
|-------------|-----------------|
| `Cargo.toml` | rust |
| `go.mod` | go |
| `pyproject.toml`, `setup.py`, `requirements.txt`, `Pipfile` | python |
| `package.json` | web |
| `helmfile.yaml`, `kustomization.yaml`, `Chart.yaml` | k8s |
| `Dockerfile` (no language markers) | devops |

## Profile Management

```bash
ws profile list               # list available profiles
ws profile create myprofile   # interactive profile generator
ws profile delete myprofile   # delete a custom profile
```

The `create` command walks through base image selection, system packages,
mise tools, and Docker-in-docker support. Built-in profiles cannot be
deleted.

## Creating a New Profile (manual)

Each profile lives in `profiles/<name>/` with these files:

```
profiles/myprofile/
├── devcontainer.json   # required — container config
├── Dockerfile          # required — base image + system packages
└── mise.toml           # optional — tool versions for this profile
```

### Step 1: Create directory

```bash
mkdir -p profiles/myprofile
```

### Step 2: Create `devcontainer.json`

```jsonc
{
	"name": "MyProfile",
	"build": { "dockerfile": "Dockerfile" },
	"features": {
		"ghcr.io/devcontainers/features/common-utils:2": {
			"installZsh": true,
			"configureZshAsDefaultShell": true,
			"installOhMyZsh": false
		},
		"ghcr.io/devcontainers/features/git:1": {},
		"ghcr.io/devcontainers/features/github-cli:1": {}
	},
	"mounts": [],
	"runArgs": ["--pids-limit=8192"],
	"containerEnv": {
		"WORKSPACE_PROFILE": "myprofile",
		"MISE_DATA_DIR": "/home/vscode/.local/share/mise"
	},
	"postCreateCommand": "bash .devcontainer/post-create.sh",
	"remoteUser": "vscode"
}
```

The `WORKSPACE_PROFILE` env var identifies the profile in `ws list` output. `MISE_DATA_DIR` keeps
mise on its real installs when a command runs with another `HOME`; without it, the mise shims
under a fake `HOME` recurse through the `go` shim until the container runs out of processes.
`--pids-limit=8192` caps the container's task count: a fork bomb gets
`fork: Resource temporarily unavailable` instead of filling the Docker VM with processes. It does
not cap memory.

### Step 3: Create `Dockerfile`

```dockerfile
FROM mcr.microsoft.com/devcontainers/base:ubuntu-24.04

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl iproute2 \
    && rm -rf /var/lib/apt/lists/*

ENV PATH="/home/vscode/.local/bin:${PATH}"
```

Add any system-level packages your profile needs to the `apt-get install` line.

### Step 4: Add tools via `mise.toml` (optional)

```toml
[tools]
node = "lts"
python = "latest"
```

Chezmoi installs mise for the container user. During setup,
`shared/post-create.sh` installs a snapshot of the workspace profile as
`~/.config/mise/config.local.toml`. Its versions override the global config.
Use `latest` unless a specific version is required.

### Customization examples

**Add extra devcontainer features:**

```jsonc
"features": {
	// ... common-utils, git, github-cli ...
	"ghcr.io/devcontainers/features/docker-in-docker:2": {}
}
```

**Mount host directories:**

```jsonc
"mounts": [
	"source=${localEnv:HOME}/datasets,target=/home/vscode/datasets,type=bind,readonly"
]
```

## Proxy networking

Use the matching `ws` build and its [isolated egress
runbook](https://github.com/rtxnik/workspace-cli/blob/main/docs/isolated-egress.md)
to install or recover either proxy. This directory holds the canonical image
recipes in `profiles/proxy`, with separate build targets `primary`,
`residential`, `primary-guard` and `residential-guard`. Build them through
`ws proxy up --mode MODE` from an unmodified checkout or its installed
chezmoi assets. The CLI verifies the recipe contents against its embedded pin.
Private upstream profiles are stored outside the dotfiles source.

## SSH agent

Use `WS_DOCKER_DESKTOP_SSH_AGENT=1 ws new NAME PROFILE` to request a read-only
mount of `/run/host-services/ssh-auth.sock` from a checked Docker Desktop
engine on macOS. Any built-in profile works with this setting. Ordinary
DevPod SSH forwarding remains available in environments without the mount.
Built-in profiles use the Ubuntu base and the common-utils feature's Zsh
support. The shared setup checks Zsh, `ssh-add`, GNU `timeout`, and the
actual login shell before it proceeds.

Chezmoi installs an executable `~/.local/bin/devpod-ssh-agent` and
`~/.zshenv`. A Zsh login or non-login shell in a container keeps a responsive
forwarded agent, including one with no identities. It may switch a temporary
DevPod socket to the stable path if the two agents report the same set of
SHA-256 fingerprints. It can also use the stable socket when the forwarded
agent is unavailable. Each query has a two-second hard limit. Bash and
processes that never start Zsh keep their inherited SSH settings.

The macOS LaunchAgent prefers the user's GPG agent and can start it if the
socket is missing at login. The existing YubiKey-agent path is a fallback.
The bridge refresh does not restart scdaemon. The Zsh selector separately
checks whether the socket answers an SSH agent request.

Generated `.devcontainer` files are per-project copies. Update an old
project's saved JSON and scripts deliberately before creating a container
from it. A running container with an existing mount can use updated
selector files in a new Zsh. Adding a missing bind mount requires planned
container recreation.

## Local checks

Run `scripts/check.sh` with Bash, Python 3, jq and the standard GNU
utilities. To also verify actual Zsh startup and install the selector and
shim into a temporary home, run
`python3 tests/egress/test_agent_selector.py --startup` with chezmoi and Zsh
on PATH. Run `bats scripts/tests/test-yubikey-bridge-and-profiles.bats` for
the Linux bridge fixtures. These tests use fake agent sockets and system
commands. With a checksum-verified Xray v26.2.6 binary, run
`python3 -B tests/egress/test_dns_through_socks.py /path/to/xray` to exercise
the DNS forwarding through a local fake SOCKS server. Real Docker, launchd
and hardware checks require the environments in the runbook.
