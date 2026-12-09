---
bump: minor
---

- **Dotfiles release by the release train of ai-agents-infra.** A pull request now merges into
  `main` by itself once its checks pass, and the owner's merge of a release pull request into
  `stable` is a release. The release names first the files a machine runs or applies, under
  "Applied on every machine". Until a later change moves every machine to `stable`, chezmoi still
  applies `main`.
