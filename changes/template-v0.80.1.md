---
bump: patch
---

- **Dependabot's pull requests pass `gates` without a change note.** The repository follows the
  ai-agents-infra template v0.80.1: `gates` asks Dependabot for no note, and the next release with
  a note takes its updates. Dependabot leaves `gates.yml`, `release.yml`, `release-pr.yml` and
  `owner-approval.yml` alone: the template updates their pins.
