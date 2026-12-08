#!/usr/bin/env bats
# DevPod containers get dotfiles only. On host devpod, .chezmoiignore keeps the
# repository's own files and the profiles of other projects out of the home
# folder, and the cleanup script removes the copies that earlier applies left
# there, with the old claude.ai cloud bootstrap; the container's own profile
# stays, and so does a profile made in the container.
# On every other host nothing changes: the script renders empty and the
# ignore rules do not apply. Needs chezmoi; skipped without it.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SCRIPT="${REPO_ROOT}/.chezmoiscripts/run_onchange_after_devpod-remove-repo-copies.sh.tmpl"

setup() {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  H="${BATS_TEST_TMPDIR}/home"
  mkdir -p "$H"
}

# cz <host> <chezmoi args...> : chezmoi on this repository with that host's
# data, kept away from the real home, config, state and cache.
cz() {
  local host="$1"
  shift
  printf 'data:\n  host: "%s"\n' "$host" > "${BATS_TEST_TMPDIR}/chezmoi.yaml"
  XDG_CACHE_HOME="${BATS_TEST_TMPDIR}/cache" chezmoi --source "$REPO_ROOT" --destination "$H" \
    --config "${BATS_TEST_TMPDIR}/chezmoi.yaml" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --no-tty "$@"
}

# Only files matching tracked blobs qualify as earlier copies.
seed_home() {
  mkdir -p "$H/docs" "$H/scripts/core" "$H/.config/workspaces/cloud" "$H/.config/workspaces/shared"
  git -C "$REPO_ROOT" show HEAD:README.md > "$H/README.md"
  git -C "$REPO_ROOT" show HEAD:scripts/core/path > "$H/scripts/core/path"
  touch "$H/setup" "$H/docs/local-notes" "$H/.config/workspaces/cloud/unknown"
  ln -s "$H/docs" "$H/tests"
  for p in default rwctl spatial mine; do
    mkdir -p "$H/.config/workspaces/profiles/$p"
    if [[ $p == mine ]]; then
      touch "$H/.config/workspaces/profiles/$p/Dockerfile"
    else
      git -C "$REPO_ROOT" show "HEAD:dot_config/workspaces/profiles/$p/Dockerfile" \
        > "$H/.config/workspaces/profiles/$p/Dockerfile"
    fi
  done
}

@test "off DevPod the cleanup script renders empty, so chezmoi never runs it" {
  for host in macos linux-other ios; do
    cz "$host" execute-template < "$SCRIPT" > "${BATS_TEST_TMPDIR}/out" 2>/dev/null
    if [ -s "${BATS_TEST_TMPDIR}/out" ]; then
      echo "renders for host $host"
      return 1
    fi
  done
}

@test "on DevPod the cleanup script removes the copies and keeps the own profile and one made here" {
  seed_home
  cz devpod execute-template < "$SCRIPT" > "${BATS_TEST_TMPDIR}/cleanup.sh" 2>/dev/null
  export WORKSPACE_PROFILE=default
  run bash "${BATS_TEST_TMPDIR}/cleanup.sh"
  [ "$status" -eq 0 ]
  for gone in README.md scripts .config/workspaces/profiles/rwctl .config/workspaces/profiles/spatial; do
    [ ! -e "$H/$gone" ]
  done
  for kept in setup docs/local-notes tests .config/workspaces/cloud/unknown \
    .config/workspaces/profiles/default/Dockerfile .config/workspaces/profiles/mine/Dockerfile; do
    [ -e "$H/$kept" ]
  done
}

@test "without WORKSPACE_PROFILE the cleanup script keeps only a profile made here" {
  seed_home
  cz devpod execute-template < "$SCRIPT" > "${BATS_TEST_TMPDIR}/cleanup.sh" 2>/dev/null
  unset WORKSPACE_PROFILE
  run bash "${BATS_TEST_TMPDIR}/cleanup.sh"
  [ "$status" -eq 0 ]
  [ "$(ls -A "$H/.config/workspaces/profiles")" = mine ]
}

@test "cleanup preserves a matching file under a symlinked parent" {
  mkdir -p "$H/scripts" "$BATS_TEST_TMPDIR/outside"
  git -C "$REPO_ROOT" show HEAD:scripts/core/path > "$BATS_TEST_TMPDIR/outside/path"
  ln -s "$BATS_TEST_TMPDIR/outside" "$H/scripts/core"
  cz devpod execute-template < "$SCRIPT" > "$BATS_TEST_TMPDIR/cleanup.sh"
  bash "$BATS_TEST_TMPDIR/cleanup.sh"
  [ -f "$BATS_TEST_TMPDIR/outside/path" ]
}

@test "only the installed name of a chezmoi dotfile qualifies for cleanup" {
  local seed="$H/.config/workspaces/profiles/spatial/seed"
  mkdir -p "$seed"
  git -C "$REPO_ROOT" show HEAD:dot_config/workspaces/profiles/spatial/seed/dot_gitignore > "$seed/.gitignore"
  cp "$seed/.gitignore" "$seed/dot_gitignore"
  cz devpod execute-template < "$SCRIPT" > "$BATS_TEST_TMPDIR/cleanup.sh"
  WORKSPACE_PROFILE=default bash "$BATS_TEST_TMPDIR/cleanup.sh"
  [ ! -e "$seed/.gitignore" ]
  [ -f "$seed/dot_gitignore" ]
}

@test "on DevPod chezmoi ignores the repository files and other projects' profiles" {
  export WORKSPACE_PROFILE=spatial
  run cz devpod ignored
  [ "$status" -eq 0 ]
  for path in README.md setup docs scripts tests \
    .config/workspaces/profiles/rwctl .config/workspaces/profiles/default; do
    if ! grep -qxF "$path" <<<"$output"; then
      echo "not ignored: $path"
      return 1
    fi
  done
  if grep -qE '^\.config/workspaces/(profiles/spatial|shared|README\.md)' <<<"$output"; then
    echo "ignored what the container needs: $output"
    return 1
  fi
}

@test "off DevPod chezmoi ignores none of them" {
  export WORKSPACE_PROFILE=default
  for host in macos linux-other ios; do
    run cz "$host" ignored
    [ "$status" -eq 0 ]
    if grep -qE '^(README\.md|setup|docs|scripts|tests|\.config/workspaces/.*)$' <<<"$output"; then
      echo "host $host ignores: $output"
      return 1
    fi
  done
}
