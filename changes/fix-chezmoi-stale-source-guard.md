---
bump: patch
---

- **A chezmoi source left on another branch now says how far behind the release it is.** The
  warning after `chezmoi update` reads, for example, `is on fix/proxy, not main, 42 commits behind
  the release (origin/stable)`, so an old branch no longer passes for a good update. Offline, the
  warning names the branch only. Nothing changes for a source on `stable` or `main`.
