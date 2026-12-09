---
bump: patch
---

- **A command run with another `HOME` no longer fork-bombs the container through mise.** Every
  profile's `containerEnv` and `~/.zprofile` set `MISE_DATA_DIR` to `~/.local/share/mise`, so a
  mise shim under a fake `HOME` still finds its installs instead of recursing through the `go` shim.
  Containers get it after a rebuild (`ws`/DevPod recreate); login shells after `chezmoi apply` and
  a new shell.
