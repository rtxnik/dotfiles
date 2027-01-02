# dotfiles

The owner's dotfiles, managed with chezmoi: shell, editors and the DevPod workspace profiles, for the Mac and every container.

## Commands

- Checks: `scripts/check.sh` — this repository's tests, linters and build in one script. The `gates`
  CI workflow runs the same script. If it does not exist yet, create it when the first test or
  linter appears, and make it executable (`chmod +x`): CI fails on one that is not.
- Gates: `prek run --all-files` — file checks and secrets in staged changes; the commit-msg hook
  rejects AI attribution. CI runs both again and scans the pushed commits for secrets.
  After cloning, enable the hooks once: `prek install --hook-type pre-commit --hook-type commit-msg`.
  A test fixture that looks like a secret: allow that pattern narrowly in `.gitleaks.toml` (both
  scans read it); do not edit the gate files, the template manages them.

## Project decisions

- Instructions and tracker: reply to the owner in Russian, write everything in the repository in
  English. Tracker: GitHub Issues, see [tracker](docs/agents/issue-tracker.md).
- Start, delivery and cleanup: the task flow of the base layer (your user-level instructions and
  the skill `orca-worktree`). This repository adds one step to it, the wait for `Install` below.
- Checks: run `scripts/check.sh` and the gates before each commit. The `gates` CI workflow is the
  required check and must pass on the PR head.
  `Install` (a real first install on Arch Linux and macOS) is not required: GitHub merges without it,
  so wait for it and read a failure before you turn on auto-merge.
- Domain: `GLOSSARY.md` and `docs/adr/`, created by `domain-modeling` only when a term or decision is settled.
- Evidence: in the PR description — what was checked, with commands and results.

## Task workflow

1. Restate the outcome, scope and acceptance checks. Look for existing work before editing.
2. Implement within the scope. Run the affected checks. Review the diff once on three axes
   (Standards, Spec, Risk) with `code-review`, fix blocking findings in one pass, rerun the checks.
3. Deliver by the task flow of the base layer with `ship` (PR body: `pr`). Report with `recap`.

## Gotchas

- Add one line per surprise that the code does not show. Delete lines that stop being true.
- A mise shim run with another `HOME` and no `MISE_DATA_DIR` (a container built before the pin,
  `env -i`) recurses through the `go` shim into a fork bomb: resolve the tool with `mise which <tool>`
  before changing `HOME`, or set `MISE_DATA_DIR=/home/vscode/.local/share/mise` in that command.
- Every machine applies `stable`, not `main`: a merged PR reaches no machine until the owner's
  release and the next `chezmoi update`. Exceptions stay on `main`: a source the switch script
  refused (it prints why) and a source outside `~/.local/share/chezmoi`.
