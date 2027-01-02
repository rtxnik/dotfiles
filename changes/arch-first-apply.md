---
bump: patch
---

- **The first `chezmoi apply` gets through on Arch Linux.** The `ws` install script gets `minisign`
  from `pacman` where there is neither `apt-get` nor `brew`; it used to stop there, before any tool
  was installed. On a Linux machine Alacritty now has its gruvbox theme and a font that looks the
  same size as on the Mac, `vault` works, and zsh finds the autosuggestions of the Arch package.
  The Mac keeps its settings, and a container still gets no `vault`.
