# Changelog

## 0.1.0 — 2026-12-09

- **Dotfiles release by the release train of ai-agents-infra.** A pull request now merges into
  `main` by itself once its checks pass, and the owner's merge of a release pull request into
  `stable` is a release. The release names first the files a machine runs or applies, under
  "Applied by chezmoi". Until a later change moves every machine to `stable`, chezmoi still
  applies `main`.

- **A command run with another `HOME` no longer fork-bombs the container through mise.** Every
  profile's `containerEnv` and `~/.zprofile` set `MISE_DATA_DIR` to `~/.local/share/mise`, so a
  mise shim under a fake `HOME` still finds its installs instead of recursing through the `go` shim.
  Every profile also caps the container at 8192 tasks (`--pids-limit`): a fork bomb fails with
  `fork: Resource temporarily unavailable` instead of filling the Docker VM with processes. Containers
  get both after a rebuild (`ws`/DevPod recreate); login shells get the pin after `chezmoi apply`
  and a new shell.
