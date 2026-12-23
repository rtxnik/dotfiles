---
bump: minor
---

- **`agents-update` on the Mac runs the released `update-all.sh` of ai-agents-infra.** The shell
  function reads the script from that repository's `stable` through `gh` and passes its arguments
  on, so the Mac needs no checkout of it. If `gh` cannot read the script, nothing runs.
