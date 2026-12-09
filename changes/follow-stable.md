---
bump: minor
---

- **Every machine applies `stable`, the released dotfiles.** `setup`, the README's quick start and
  the containers' `post-create.sh` set dotfiles up from `stable`, and a machine set up from `main`
  switches its chezmoi source to `stable` on its next `chezmoi update`. A source with local
  changes or on another branch stays as it is and prints the command:
  `git -C ~/.local/share/chezmoi fetch origin stable && git -C ~/.local/share/chezmoi switch stable`.
