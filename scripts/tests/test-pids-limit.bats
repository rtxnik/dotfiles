#!/usr/bin/env bats
# Every workspace container is capped at 8192 processes: a runaway command then
# fails with "fork: Resource temporarily unavailable" inside its container
# instead of filling the Docker VM with processes. Memory is not capped.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "every profile caps its processes" {
  for f in "$REPO_ROOT"/dot_config/workspaces/profiles/*/devcontainer.json; do
    jq -e '.runArgs | index("--pids-limit=8192")' "$f" >/dev/null || { echo "missing in $f"; return 1; }
  done
}
