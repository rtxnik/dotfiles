#!/usr/bin/env bats

@test "the primary proxy accepts every documented transport example" {
  root="$BATS_TEST_DIRNAME/../.."
  assets="$root/dot_config/workspaces/profiles/proxy"
  example="$root/dot_config/xray/config.json.example"
  source <(sed -n '/# BEGIN shared profile helpers/,/# END shared profile helpers/p' "$assets/proxy-runtime.sh")
  source <(sed -n '/# BEGIN fixed-egress profile/,/# END fixed-egress profile/p' "$assets/entrypoint.sh")
  transports=$(jq -er '._transport_examples | keys[] | select(startswith("_") | not)' "$example")
  while IFS= read -r transport; do
    jq --arg transport "$transport" '
      .outbounds[0].streamSettings = ._transport_examples[$transport] |
      .outbounds[0].settings.vnext[0] += {address:"8.8.8.8",port:443}
    ' "$example" >"$BATS_TEST_TMPDIR/profile"
    strict_profile_config "$BATS_TEST_TMPDIR/profile" "$BATS_TEST_TMPDIR/config" 1.1.1.1 8.8.8.8
  done <<<"$transports"
}
