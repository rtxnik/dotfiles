#!/usr/bin/env bats
# Every machine applies stable, which moves only with the owner's release. On
# its next apply, a machine whose chezmoi source is a clean, pushed checkout of
# main switches it to stable; any other state stays as it is, with a note that
# says how far behind the release it is. A source on stable with local changes
# or commits gets a note too. A
# source outside the default path, such as this repository in a test, is left
# alone. Needs chezmoi; skipped without it.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
SCRIPT="${REPO_ROOT}/.chezmoiscripts/run_after_follow-stable.sh.tmpl"

setup() {
  command -v chezmoi >/dev/null 2>&1 || skip "chezmoi not on PATH"
  # Pin mise to the real installs before HOME changes: a mise shim under a fake
  # HOME finds no tools and recurses into a fork bomb (AGENTS.md, Gotchas).
  export MISE_DATA_DIR="${MISE_DATA_DIR:-$HOME/.local/share/mise}"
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

head_of() { git -C "$source_dir" rev-parse --abbrev-ref HEAD; }

# stays <reason> : the source stayed on its branch and the note names the reason.
stays() {
  [ "$status" -eq 0 ]
  [[ "$output" == *"$1"* ]]
  [[ "$output" == *"next chezmoi update switches it to stable"* ]]
}

@test "a clean checkout of main switches to stable and tracks it" {
  run follow
  [ "$status" -eq 0 ]
  [ "$(head_of)" = stable ]
  [ "$(git -C "$source_dir" rev-parse --abbrev-ref '@{upstream}')" = origin/stable ]
  [ "$(git -C "$source_dir" log -1 --format=%s)" = released ]
}

@test "a source on stable stays quiet" {
  follow
  run follow
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(head_of)" = stable ]
}

@test "local changes stay, with the command to switch" {
  touch "$source_dir/draft"
  run follow
  stays "has local changes"
  [ "$(head_of)" = main ]
}

@test "another branch stays, with the command to switch" {
  git -C "$source_dir" switch -q -c topic
  run follow
  stays "is on topic, not main"
  [ "$(head_of)" = topic ]
}

# release_more <n> : the owner releases n more commits; the source fetches them,
# as chezmoi update's pull does before the script runs.
release_more() {
  git -C "$origin" switch -q stable
  for i in $(seq "$1"); do git -C "$origin" commit -q --allow-empty -m "release-$i"; done
  git -C "$origin" switch -q main
  git -C "$source_dir" fetch -q
}

@test "another branch says how far it is behind the release" {
  git -C "$source_dir" switch -q -c topic
  release_more 2
  run follow
  stays "is on topic, not main, 2 commits behind the release (origin/stable)"
  [ "$(head_of)" = topic ]
}

@test "another branch one commit behind says so in the singular" {
  git -C "$source_dir" switch -q -c topic
  release_more 1
  run follow
  stays "is on topic, not main, 1 commit behind the release (origin/stable)"
  [ "$(head_of)" = topic ]
}

@test "another branch level with the release gives no count" {
  git -C "$source_dir" switch -q -c topic
  run follow
  stays "is on topic, not main, so it stays"
}

@test "another branch with no known stable still names the branch" {
  git -C "$source_dir" switch -q -c topic
  git -C "$source_dir" update-ref -d refs/remotes/origin/stable
  run follow
  stays "is on topic, not main, so it stays"
}

@test "local changes on stable are named" {
  follow
  touch "$source_dir/draft"
  run follow
  [ "$status" -eq 0 ]
  [[ "$output" == *"has local changes or commits on stable"* ]]
  [ "$(head_of)" = stable ]
}

@test "local commits on stable are named" {
  follow
  git -C "$source_dir" commit -q --allow-empty -m mine
  run follow
  [ "$status" -eq 0 ]
  [[ "$output" == *"has local changes or commits on stable"* ]]
  [ "$(head_of)" = stable ]
}

@test "a detached HEAD stays, with the command to switch" {
  git -C "$source_dir" switch -q --detach
  run follow
  stays "is on a detached HEAD, not main"
  [ "$(head_of)" = HEAD ]
}

@test "an origin without stable stays, and says why" {
  git -C "$origin" branch -q -D stable
  run follow
  stays "could not fetch stable from origin"
  [ "$(head_of)" = main ]
}

@test "a failed switch leaves the apply successful" {
  touch "$source_dir/.git/index.lock"
  run follow
  stays "could not switch to stable"
  rm "$source_dir/.git/index.lock"
  [ "$(head_of)" = main ]
}

@test "an ignored local file that stable tracks stays intact" {
  printf 'state/\n' > "$origin/.gitignore"
  git -C "$origin" add .gitignore
  git -C "$origin" commit -q -m ignore-state
  git -C "$source_dir" pull -q
  git -C "$origin" switch -q stable
  mkdir -p "$origin/state" && echo released > "$origin/state/x"
  git -C "$origin" add state/x && git -C "$origin" commit -q -m track-state
  git -C "$origin" switch -q main
  mkdir -p "$source_dir/state" && echo mine > "$source_dir/state/x"
  run follow
  stays "could not switch to stable"
  [ "$(cat "$source_dir/state/x")" = mine ]
  [ "$(head_of)" = main ]
}

@test "commits on main that origin does not have stay" {
  git -C "$source_dir" commit -q --allow-empty -m local
  run follow
  stays "has commits on main that origin does not have"
  [ "$(head_of)" = main ]
}

@test "a local stable behind origin moves to origin/stable and tracks it" {
  git -C "$source_dir" branch -q --no-track stable origin/stable
  git -C "$origin" switch -q stable
  git -C "$origin" commit -q --allow-empty -m released-again
  run follow
  [ "$status" -eq 0 ]
  [ "$(head_of)" = stable ]
  [ "$(git -C "$source_dir" log -1 --format=%s)" = released-again ]
  [ "$(git -C "$source_dir" rev-parse --abbrev-ref '@{upstream}')" = origin/stable ]
}

@test "a local stable with its own commits stays" {
  git -C "$source_dir" switch -q -c stable origin/stable
  git -C "$source_dir" commit -q --allow-empty -m mine
  git -C "$source_dir" switch -q main
  run follow
  stays "local stable branch with commits"
  [ "$(head_of)" = main ]
  [ "$(git -C "$source_dir" log -1 --format=%s stable)" = mine ]
}

@test "an unreachable origin leaves the apply successful" {
  git -C "$source_dir" remote set-url origin "${BATS_TEST_TMPDIR}/gone"
  run follow
  stays "could not fetch origin"
  [ "$(head_of)" = main ]
}

@test "a source outside the default path renders no script" {
  [ -z "$(render "$REPO_ROOT")" ]
}
