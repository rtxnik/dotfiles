---
bump: minor
---

- **Every machine applies `stable`, the released dotfiles.** `setup`, the README's quick start and
  the containers' `post-create.sh` set dotfiles up from `stable`. A machine set up from `main`
  switches its chezmoi source to `stable` on its next `chezmoi update`, if the checkout is clean
  and pushed, and applies `stable` from the update after that. A source with local changes,
  commits not on `origin`, a local `stable` with its own commits, another branch or no network
  stays on `main` and prints why; once that is resolved, the next `chezmoi update` switches it.
  A source outside `~/.local/share/chezmoi` is left alone, with no note: switch it by hand.
