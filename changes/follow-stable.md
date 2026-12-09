---
bump: minor
---

- **Every machine applies `stable`, the released dotfiles.** `setup`, the README's quick start and
  the containers' `post-create.sh` set dotfiles up from `stable`. A machine set up from `main`
  switches its chezmoi source to `stable` on its next `chezmoi update`, if the checkout is clean
  and pushed, and applies `stable` from the update after that. A source with local changes, commits
  not on `origin`, another branch or no network stays as it is and prints the command:
  `git -C ~/.local/share/chezmoi fetch origin stable && git -C ~/.local/share/chezmoi switch stable`.
