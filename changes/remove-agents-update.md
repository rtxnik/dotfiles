---
bump: minor
---

- **The Mac's shell function `agents-update` is gone: use `ws agents-update`.** `ws` has the same
  command since 0.13.0, with help and clear errors when `gh` is missing or the download fails.
  `chezmoi update` installs the latest `ws`, but keeps an older one when `WS_PIN` names it or the
  release lookup fails: if `ws --version` is below 0.13.0, unset `WS_PIN` and run `chezmoi apply`
  online. A shell that is already open keeps the old function until it is closed.
