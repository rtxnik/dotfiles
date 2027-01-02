---
bump: patch
---

- **Every pull request is installed for real on Arch Linux and macOS.** The workflow `Install` runs
  `setup` on a clean system of each kind, applies the dotfiles a second time and starts zsh and the
  tools, so a change for one system that breaks the other shows up before the merge. It is not a
  required check, because Arch is a rolling release and can break by itself. Machines get nothing new.
