---
bump: patch
---

- **A command run with another `HOME` no longer fork-bombs the container through mise.** Every
  profile's `containerEnv` and `~/.zprofile` set `MISE_DATA_DIR` to `~/.local/share/mise`, so a
  mise shim under a fake `HOME` still finds its installs instead of recursing through the `go` shim.
  Every profile also caps the container at 8192 tasks (`--pids-limit`): a fork bomb fails with
  `fork: Resource temporarily unavailable` instead of filling the Docker VM with processes. Containers
  get both after a rebuild (`ws`/DevPod recreate); login shells get the pin after `chezmoi apply`
  and a new shell.
