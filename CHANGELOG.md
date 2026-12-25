# Changelog

## 0.4.0 — 2026-12-25

- **The Mac's shell function `agents-update` is gone: use `ws agents-update`.** `ws` has the same
  command since 0.13.0, with help and clear errors when `gh` is missing or the download fails.
  `chezmoi update` installs the latest `ws`, but keeps an older one when `WS_PIN` names it or the
  release lookup fails: if `ws --version` is below 0.13.0, unset `WS_PIN` and run `chezmoi apply`
  online. A shell that is already open keeps the old function until it is closed.

## 0.3.0 — 2026-12-23

- **`agents-update` on the Mac updates the agent layer in every DevPod container.** The shell
  function reads the released `update-all.sh` from the `stable` of ai-agents-infra through `gh` and
  passes its arguments on, so the Mac needs no checkout of that repository. It needs `devpod`, `jq`
  and `gh` signed in as the owner; dotfiles install none of them.

## 0.2.2 — 2026-12-15

- **A chezmoi source that drifted from the release now says so on every update.** A source left on
  another branch prints how many released commits it lacks, for example `is on fix/proxy, not
  main, 42 commits behind the release (origin/stable)`, so an old branch no longer passes for a
  good update. A source on `stable` warns when it carries local changes or commits, which
  `chezmoi update` rebases onto the release and applies. A clean source on `stable` stays quiet.

## 0.2.1 — 2026-12-10

- **Dependabot's pull requests pass `gates` without a change note.** The repository follows the
  ai-agents-infra template v0.80.1: `gates` asks Dependabot for no note, and the next release with
  a note takes its updates. Dependabot leaves `gates.yml`, `release.yml`, `release-pr.yml` and
  `owner-approval.yml` alone: the template updates their pins.

## 0.2.0 — 2026-12-09

- **Every machine applies `stable`, the released dotfiles.** `setup`, the README's quick start and
  the containers' `post-create.sh` set dotfiles up from `stable`. A machine set up from `main`
  switches its chezmoi source to `stable` on its next `chezmoi update`, if the checkout is clean
  and pushed, and applies `stable` from the update after that. A source with local changes,
  commits not on `origin`, a local `stable` with its own commits, another branch or no network
  stays on `main` and prints why; once that is resolved, the next `chezmoi update` switches it.
  A source outside `~/.local/share/chezmoi` is left alone, with no note: switch it by hand.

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
