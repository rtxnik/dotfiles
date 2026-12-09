---
bump: patch
---

- **A command run with another `HOME` no longer fork-bombs the container through mise.** Every
  profile's `containerEnv` and `~/.zprofile` set `MISE_DATA_DIR` to `~/.local/share/mise`, so a
  mise shim under a fake `HOME` still finds its installs instead of recursing through the `go` shim,
  and every profile caps the container at 8192 processes (`--pids-limit`), so a runaway command
  fails with `fork: Resource temporarily unavailable` instead of taking the Docker VM down.
  Containers get both after a rebuild (`ws`/DevPod recreate); login shells get the pin after
  `chezmoi apply` and a new shell.
