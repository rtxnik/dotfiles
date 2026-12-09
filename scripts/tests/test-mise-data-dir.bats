#!/usr/bin/env bats
# A mise shim run with another HOME finds no tools and recurses through the go
# shim into a fork bomb. Every container and every login shell pins
# MISE_DATA_DIR to the real installs, so a fake HOME no longer reaches mise.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

@test "every profile pins MISE_DATA_DIR in containerEnv" {
  for f in "$REPO_ROOT"/dot_config/workspaces/profiles/*/devcontainer.json; do
    jq -e '.containerEnv.MISE_DATA_DIR == "/home/vscode/.local/share/mise"' "$f" >/dev/null \
      || { echo "missing in $f"; return 1; }
  done
}

@test "login shells pin MISE_DATA_DIR" {
  grep -qxF 'export MISE_DATA_DIR="${MISE_DATA_DIR:-$HOME/.local/share/mise}"' "$REPO_ROOT/dot_zprofile"
}

@test "every profile caps its processes, so a runaway command cannot take the VM down" {
  for f in "$REPO_ROOT"/dot_config/workspaces/profiles/*/devcontainer.json; do
    jq -e '.runArgs | index("--pids-limit=8192")' "$f" >/dev/null || { echo "missing in $f"; return 1; }
  done
}
