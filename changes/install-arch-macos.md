---
bump: patch
---

- **The first install works to the end on a clean Arch Linux, and every pull request proves it.**
  `chezmoi apply` stopped at Node, which needs the package `libatomic`, and each new zsh complained
  about gpg-agent, which needs the folder `~/.gnupg`: it now sets up both. The workflow `Install`
  runs `setup` on a clean Arch Linux and on GitHub's macOS, applies the dotfiles a second time and
  starts zsh, Neovim and the tools, so a change for one system that breaks the other shows up
  before the merge. It is not a required check, because Arch is a rolling release and can break by
  itself.
