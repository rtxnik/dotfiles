#!/usr/bin/env bats
# Every machine applies stable, which moves only with the owner's release. On
# its next apply, a machine whose chezmoi source is a clean checkout of main
# switches it to stable; any other state stays as it is, with a note. A source
# outside the default path, such as this repository in a test, is left alone.
# Needs chezmoi; skipped without it.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SCRIPT="${REPO_ROOT}/.chezmoiscripts/run_after_follow-stable.sh.tmpl"

setup() {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  export HOME="${BATS_TEST_TMPDIR}/home"
  export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com \
    GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  mkdir -p "$HOME"
  origin="${BATS_TEST_TMPDIR}/origin"
  source_dir="$HOME/.local/share/chezmoi"
  git init -q -b main "$origin"
  git -C "$origin" commit -q --allow-empty -m released
  git -C "$origin" branch stable
  git -C "$origin" commit -q --allow-empty -m unreleased
  git clone -q "$origin" "$source_dir"
  printf '{}\n' > "${BATS_TEST_TMPDIR}/chezmoi.json"
}

# render <source> : the script as chezmoi renders it for that source.
render() {
  chezmoi --source "$1" --destination "$HOME" --config "${BATS_TEST_TMPDIR}/chezmoi.json" \
    --persistent-state "${BATS_TEST_TMPDIR}/state.boltdb" --no-tty execute-template < "$SCRIPT"
}

follow() {
  render "$source_dir" > "${BATS_TEST_TMPDIR}/follow.sh"
  bash "${BATS_TEST_TMPDIR}/follow.sh"
}

@test "a clean checkout of main switches to stable and tracks it" {
  run follow
  [ "$status" -eq 0 ]
  [ "$(git -C "$source_dir" rev-parse --abbrev-ref HEAD)" = stable ]
  [ "$(git -C "$source_dir" rev-parse --abbrev-ref '@{upstream}')" = origin/stable ]
  [ "$(git -C "$source_dir" log -1 --format=%s)" = released ]
}

@test "a source on stable stays quiet" {
  follow
  run follow
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(git -C "$source_dir" rev-parse --abbrev-ref HEAD)" = stable ]
}

@test "local changes or another branch stay, with the command to switch" {
  touch "$source_dir/draft"
  run follow
  [ "$status" -eq 0 ]
  [[ "$output" == *"git -C"*"switch stable"* ]]
  [ "$(git -C "$source_dir" rev-parse --abbrev-ref HEAD)" = main ]
  rm "$source_dir/draft"
  git -C "$source_dir" switch -q -c topic
  run follow
  [ "$status" -eq 0 ]
  [[ "$output" == *"switch stable"* ]]
  [ "$(git -C "$source_dir" rev-parse --abbrev-ref HEAD)" = topic ]
}

@test "a source outside the default path renders no script" {
  [ -z "$(render "$REPO_ROOT")" ]
}
