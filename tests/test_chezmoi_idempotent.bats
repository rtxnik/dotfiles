#!/usr/bin/env bats

load 'test_helper'

setup() {
  export CHEZMOI_SOURCE_DIR="$BATS_TEST_TMPDIR/checkout"
  git init -q "$CHEZMOI_SOURCE_DIR"
  cp "$REPO_ROOT/.pre-commit-config.yaml" "$CHEZMOI_SOURCE_DIR/"
  chezmoi execute-template < "$REPO_ROOT/.chezmoiscripts/run_onchange_after_install_pre_commit_hooks.sh.tmpl" > "$BATS_TEST_TMPDIR/install.sh"
}

@test "apply installs both hooks in the source checkout, including a linked worktree" {
  git -C "$CHEZMOI_SOURCE_DIR" -c user.name=Test -c user.email=test@example.invalid -c commit.gpgsign=false commit --allow-empty -qm initial
  git -C "$CHEZMOI_SOURCE_DIR" worktree add -q --detach "$BATS_TEST_TMPDIR/worktree"
  cp "$REPO_ROOT/.pre-commit-config.yaml" "$BATS_TEST_TMPDIR/worktree/"
  export CHEZMOI_SOURCE_DIR="$BATS_TEST_TMPDIR/worktree"
  unset DOTFILES_REPO
  [ -f "$CHEZMOI_SOURCE_DIR/.git" ]
  bash "$BATS_TEST_TMPDIR/install.sh"
  bash "$BATS_TEST_TMPDIR/install.sh"
  for hook in pre-commit commit-msg; do
    [ -x "$(git -C "$CHEZMOI_SOURCE_DIR" rev-parse --path-format=absolute --git-path "hooks/$hook")" ]
  done
}

@test "an explicit missing checkout prints a warning" {
  run env DOTFILES_REPO="$BATS_TEST_TMPDIR/missing" bash "$BATS_TEST_TMPDIR/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *WARN* ]]
}
