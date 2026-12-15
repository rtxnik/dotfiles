---
bump: patch
---

- **A chezmoi source that drifted from the release now says so on every update.** A source left on
  another branch prints how many released commits it lacks, for example `is on fix/proxy, not
  main, 42 commits behind the release (origin/stable)`, so an old branch no longer passes for a
  good update. A source on `stable` warns when it carries local changes or commits, which
  `chezmoi update` rebases onto the release and applies. A clean source on `stable` stays quiet.
