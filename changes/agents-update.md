---
bump: minor
---

- **`agents-update` on the Mac updates the agent layer in every DevPod container.** The shell
  function reads the released `update-all.sh` from the `stable` of ai-agents-infra through `gh` and
  passes its arguments on, so the Mac needs no checkout of that repository. It needs `devpod`, `jq`
  and `gh` signed in as the owner; dotfiles install none of them.
