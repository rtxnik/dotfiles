#!/usr/bin/env bats
# DOT-02 -- recipient verification script tests.
# Production code: scripts/verify-recipients.sh (Wave 1, plan 12-03). RED until 12-03 ships.

load 'test_helper'

SCRIPT="$REPO_ROOT/scripts/verify-recipients.sh"

@test "happy_path: exit 0 when inventory matches active allowlist exactly" {
  RECIPIENTS_YAML="$FIXTURES_DIR/orphan-recipients/happy-path/.age-recipients.yaml" \
  AUTHORIZED_HOSTS_MD="$FIXTURES_DIR/orphan-recipients/happy-path/AUTHORIZED-HOSTS.md" \
    run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" =~ OK ]]
}

@test "orphan_in_template: exit 1 when inventory has a pubkey not in the allowlist" {
  RECIPIENTS_YAML="$FIXTURES_DIR/orphan-recipients/orphan-in-template/.age-recipients.yaml" \
  AUTHORIZED_HOSTS_MD="$FIXTURES_DIR/orphan-recipients/orphan-in-template/AUTHORIZED-HOSTS.md" \
    run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"extra recipients in"* ]]
  [[ "$output" =~ age19x9x9x ]]
}

@test "missing_from_template: exit 1 when allowlist has an active host with no recipient" {
  RECIPIENTS_YAML="$FIXTURES_DIR/orphan-recipients/missing-from-template/.age-recipients.yaml" \
  AUTHORIZED_HOSTS_MD="$FIXTURES_DIR/orphan-recipients/missing-from-template/AUTHORIZED-HOSTS.md" \
    run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"active hosts absent from"* ]]
  [[ "$output" =~ age18g8g8g ]]
}

@test "ignores_retired: exit 0 when allowlist has a retired row not present in inventory" {
  RECIPIENTS_YAML="$FIXTURES_DIR/orphan-recipients/ignores-retired/.age-recipients.yaml" \
  AUTHORIZED_HOSTS_MD="$FIXTURES_DIR/orphan-recipients/ignores-retired/AUTHORIZED-HOSTS.md" \
    run bash "$SCRIPT"
  [ "$status" -eq 0 ]
}

@test "missing_files: exit 1 when RECIPIENTS_YAML points at a nonexistent file" {
  RECIPIENTS_YAML="/tmp/nonexistent-$$.tmpl" \
  AUTHORIZED_HOSTS_MD="$FIXTURES_DIR/orphan-recipients/happy-path/AUTHORIZED-HOSTS.md" \
    run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" =~ "not found" ]] || [[ "$output" =~ "FAIL" ]]
}

@test "installed check requires recipient encryption and the current inventory" {
  export RECIPIENTS_YAML="$FIXTURES_DIR/orphan-recipients/happy-path/.age-recipients.yaml"
  export AUTHORIZED_HOSTS_MD="$FIXTURES_DIR/orphan-recipients/happy-path/AUTHORIZED-HOSTS.md"
  export XDG_CONFIG_HOME="$BATS_TEST_TMPDIR/config"
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  config="$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  yq '{"encryption":"age","age":{"recipients":[.active[].pubkey]}}' "$RECIPIENTS_YAML" > "$config"
  run bash "$SCRIPT" --installed
  [ "$status" -eq 0 ]
  yq -i '.age.passphrase = true' "$config"
  run bash "$SCRIPT" --installed
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot verify installed age recipients"* ]]

  yq -i '.age.passphrase = false | .age.recipients |= .[0:1]' "$config"
  run bash "$SCRIPT" --installed
  [ "$status" -eq 1 ]
  [[ "$output" == *"installed age recipients differ"* ]]
}
