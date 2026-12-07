#!/usr/bin/env bats
# The TPROXY sysctl assertion covers all/default/lo and both selected links. A glob over /proc/sys/net/ipv4/conf/* also matches
# kernel fallback tunnel devices (gre0, sit0, tunl0, erspan0, ...) that are
# auto-created in every netns on hosts with tunnel modules loaded (e.g. Docker
# Desktop VMs) BEFORE docker applies --sysctl, so conf.default never reaches
# them. They carry no traffic, so asserting their values only bricks startup.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
ENTRYPOINT="${REPO_ROOT}/dot_config/workspaces/profiles/proxy/entrypoint.sh"

@test "sysctl assert iterates the scoped datapath interface list" {
  local file
  for file in "${ENTRYPOINT}" "$(dirname "${ENTRYPOINT}")/residential-entrypoint.sh"; do
    run grep -F 'sysctl_interfaces=(all default lo "$client_if" "$uplink_if")' "$file"
    [ "$status" -eq 0 ]
    run grep -F 'for ifc in "${sysctl_interfaces[@]}"' "$file"
    [ "$status" -eq 0 ]
  done
}

@test "only the two best-effort write loops glob conf/* (asserts must not)" {
  count=$(grep -c 'for f in /proc/sys/net/ipv4/conf/' "${ENTRYPOINT}")
  [ "$count" -eq 2 ]
}
