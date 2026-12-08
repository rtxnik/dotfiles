#!/usr/bin/env bats

load 'test_helper'

setup() {
  fixture="$BATS_TEST_TMPDIR/checkout"
  git init -q "$fixture"
  args=(--destination "$BATS_TEST_TMPDIR/home" --cache "$BATS_TEST_TMPDIR/cache"
    --config "$BATS_TEST_TMPDIR/config.yaml" --persistent-state "$BATS_TEST_TMPDIR/state" --no-tty)
  mkdir -p "$BATS_TEST_TMPDIR/home"
  printf '{}\n' > "$BATS_TEST_TMPDIR/config.yaml"
}

@test "chezmoi apply installs both hooks in its source linked worktree" {
  git -C "$fixture" -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit --allow-empty -qm initial
  wt="$BATS_TEST_TMPDIR/worktree"
  git -C "$fixture" worktree add -q --detach "$wt"
  mkdir "$wt/.chezmoiscripts"
  cp "$REPO_ROOT/.chezmoiscripts/run_after_install_pre_commit_hooks.sh.tmpl" "$wt/.chezmoiscripts/"
  cp "$REPO_ROOT/.pre-commit-config.yaml" "$wt/"
  unset CHEZMOI_SOURCE_DIR DOTFILES_REPO
  [ -f "$wt/.git" ]
  for pass in 1 2; do
    chezmoi "${args[@]}" --source "$wt" apply
    for hook in pre-commit commit-msg; do
      [ -x "$(git -C "$wt" rev-parse --path-format=absolute --git-path "hooks/$hook")" ]
    done
  done
}

@test "an explicit missing checkout prints a warning" {
  run env DOTFILES_REPO="$BATS_TEST_TMPDIR/missing" bash "$REPO_ROOT/.chezmoiscripts/run_after_install_pre_commit_hooks.sh.tmpl"
  [ "$status" -eq 0 ]
  [[ "$output" == *WARN* ]]
}
