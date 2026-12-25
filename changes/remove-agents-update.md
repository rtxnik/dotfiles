---
bump: minor
---

- **The Mac's shell function `agents-update` is gone: use `ws agents-update`.** `ws` 0.13.0 has the
  same command, with help and clear errors when `gh` is missing or the download fails, and
  `chezmoi update` installs the latest `ws`. A shell that is already open keeps the old function
  until it is closed.
