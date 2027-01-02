---
bump: patch
---

- **The first install works on Arch Linux to the end, and every pull request proves it.** It also
  stopped at Node, which needs the package `libatomic`, and each new zsh complained about gpg-agent,
  which needs the folder `~/.gnupg`: both are now set up by `chezmoi apply`. The workflow `Install`
  runs `setup` on a clean Arch Linux and a clean macOS, applies the dotfiles a second time and
  starts zsh and the tools, so a change for one system that breaks the other shows up before the
  merge. It is not a required check, because Arch is a rolling release and can break by itself.
