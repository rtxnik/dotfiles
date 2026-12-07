#!/usr/bin/env bash
# The guard may inspect/exec its selected DevPods; it never creates, stops,
# removes or reconnects a workspace. Kernel policies are confined to one bridge.
set -Eeuo pipefail
umask 077

readonly CLIENT_NETWORK=ws-residential
readonly CLIENT_BRIDGE=br-ws-resid
readonly PROXY_IP=172.30.0.2
readonly PROXY_CONTAINER=dev-proxy-residential
readonly TARGET_DISCOVERY=${WS_TARGET_DISCOVERY:-devpod}
readonly CLIENT_SUBNET=172.30.0.0/16
readonly BRIDGE_IP=172.30.0.1
readonly PROXY_COMPONENT=residential-proxy
readonly INVENTORY_FILE=/run/managed-targets.json
readonly READY_FILE=/run/guard.ready
readonly SOCKET=/var/run/docker.sock
readonly API=http://localhost/v1.48
readonly CHAIN_PREFIX=WS_RESIDENT
readonly TAG=ws-residential-guard
readonly V4_FWD=${CHAIN_PREFIX}_FWD
readonly V4_INPUT=${CHAIN_PREFIX}_INPUT
readonly V6_FWD=${CHAIN_PREFIX}_V6F
readonly V6_INPUT=${CHAIN_PREFIX}_V6I
readonly POLL_SECONDS=4
readonly FIREWALL_LOCK=/guard-lock/firewall.lock
readonly ANCHOR_TAG=ws-fixed-egress-guard
readonly ANCHOR_PREFIX=WS_EGRESS

if [[ ${1:-} == --health ]]; then
    [[ -s $READY_FILE ]] || exit 1
    ready_at=$(<"$READY_FILE")
    [[ $ready_at =~ ^[0-9]{1,12}$ ]] || exit 1
    now=$(date +%s)
    (( now >= ready_at && now - ready_at <= 30 ))
    exit $?
fi

log() { printf '%s guard: %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
fail_ready() { rm -f -- "$READY_FILE"; }
api_get() {
    curl --disable --noproxy '*' --unix-socket "$SOCKET" --connect-timeout 2 \
        --max-time 8 --fail --silent --show-error "$API$1"
}
api_post() {
    curl --disable --noproxy '*' --unix-socket "$SOCKET" --connect-timeout 2 \
        --max-time 10 --fail --silent --show-error -H 'Content-Type: application/json' \
        --data-binary "$2" "$API$1"
}
host_iptables() { nsenter --target 1 --net -- "$1" -w 5 "${@:2}"; }
host_restore() { nsenter --target 1 --net -- "$1" -w 5 --noflush; }

# BEGIN workstation firewall helpers
# Print only the rules in a chain; -S output contains no counters.
chain_rules() {
    local chain=$1 line
    while IFS= read -r line; do
        [[ $line == "-A $chain "* ]] && printf '%s\n' "$line"
    done
    return 0
}

# Hooks carry our unique comment. Never delete or rewrite another owner's rule.
owned_hook() {
    # Match the complete rule we install, including either iptables rendering
    # of a safe comment. A tag substring is not proof of ownership.
    [[ $1 == "-A $2 -m comment --comment $TAG -j $3" ||
       $1 == "-A $2 -m comment --comment \"$TAG\" -j $3" ]]
}
anchor_hook() {
    [[ $1 == "-A $2 -m comment --comment $ANCHOR_TAG -j $3" ||
       $1 == "-A $2 -m comment --comment \"$ANCHOR_TAG\" -j $3" ]]
}
anchor_is_first_and_unique() {
    local chain=$1 target=$2 first='' count=0 line
    while IFS= read -r line; do
        [[ $line == "-A $chain "* ]] || continue
        [[ -n $first ]] || first=$line
        # A second jump carrying either the anchor tag or its target is
        # ambiguous even when the first jump is correctly formed.
        if [[ $line == *" --comment $ANCHOR_TAG "* || $line == *" --comment \"$ANCHOR_TAG\" "* ||
              $line == *" -j $target" || $line == *" -j $target "* ]]; then
            count=$((count + 1))
        fi
    done
    [[ $count == 1 ]] && anchor_hook "$first" "$chain" "$target"
}
hook_is_second_and_unique() {
    local chain=$1 target=$2 second='' count=0 position=0 line
    while IFS= read -r line; do
        [[ $line == "-A $chain "* ]] || continue
        position=$((position + 1))
        [[ $position != 2 ]] || second=$line
        if owned_hook "$line" "$chain" "$target"; then count=$((count + 1)); fi
    done
    [[ $count == 1 ]] && owned_hook "$second" "$chain" "$target"
}

# Losing the anchor never leaves a previously opened workstation gate in place.
# Only rewrite our own chains: do not create/reorder any parent-chain hooks when
# the existing primary guard's position cannot be established.
deny_owned_chains() {
    local restore=$1 fwd=$2 input=$3
    {
        printf '*filter\n:%s - [0:0]\n:%s - [0:0]\n' "$fwd" "$input"
        printf -- '-F %s\n-F %s\n' "$fwd" "$input"
        printf -- '-A %s -i %s -j DROP\n-A %s -o %s -j DROP\n' "$fwd" "$CLIENT_BRIDGE" "$fwd" "$CLIENT_BRIDGE"
        printf -- '-A %s -i %s -j DROP\nCOMMIT\n' "$input" "$CLIENT_BRIDGE"
    } | host_restore "$restore"
}

# One filter-table COMMIT replaces only our chains and moves only our hooks.
# No intermediate flush is visible to packets. Unrelated chains stay intact.
ensure_family() {
    local family=$1 mode=$2 command restore fwd input rules expected_fwd expected_input
    local line chain target i good=true have_docker_user=false
    local -a hook_chains hook_targets hook_anchors
    if [[ $family == 4 ]]; then
        command=iptables; restore=iptables-restore; fwd=$V4_FWD; input=$V4_INPUT
        hook_anchors=("${ANCHOR_PREFIX}_FWD" "${ANCHOR_PREFIX}_INPUT")
    else
        command=ip6tables; restore=ip6tables-restore; fwd=$V6_FWD; input=$V6_INPUT
        hook_anchors=("${ANCHOR_PREFIX}_V6F" "${ANCHOR_PREFIX}_V6I")
    fi
    rules=$(host_iptables "$command" -S) || return 1
    while IFS= read -r line; do
        [[ $line != '-N DOCKER-USER' ]] || have_docker_user=true
    done <<<"$rules"
    if [[ $family == 4 && $mode == allow ]] && ! "$have_docker_user"; then
        log 'Docker iptables DOCKER-USER chain is missing; refusing to open the gate'
        deny_owned_chains "$restore" "$fwd" "$input" || log 'ERROR: failed to close owned chains'
        return 1
    fi
    hook_chains=(FORWARD INPUT)
    hook_targets=("$fwd" "$input")
    if [[ $family == 4 ]] && "$have_docker_user"; then
        hook_chains+=(DOCKER-USER); hook_targets+=("$fwd"); hook_anchors+=("${ANCHOR_PREFIX}_FWD")
    fi
    for i in "${!hook_chains[@]}"; do
        if ! anchor_is_first_and_unique "${hook_chains[$i]}" "${hook_anchors[$i]}" <<<"$rules"; then
            log "Primary guard anchor is absent, duplicated or not first in ${hook_chains[$i]}; workstation gate stays closed"
            deny_owned_chains "$restore" "$fwd" "$input" || log 'ERROR: failed to close owned chains'
            return 1
        fi
    done
    expected_fwd=''
    if [[ $family == 4 && $mode == allow ]]; then
        # ACCEPT is deliberately restricted to packets bridged at layer 2.
        expected_fwd="-A $fwd -i $CLIENT_BRIDGE -o $CLIENT_BRIDGE -m physdev --physdev-is-bridged -j ACCEPT"$'\n'
    fi
    expected_fwd+="-A $fwd -i $CLIENT_BRIDGE -j DROP"$'\n'
    expected_fwd+="-A $fwd -o $CLIENT_BRIDGE -j DROP"
    expected_input="-A $input -i $CLIENT_BRIDGE -j DROP"
    [[ $(chain_rules "$fwd" <<<"$rules") == "$expected_fwd" ]] || good=false
    [[ $(chain_rules "$input" <<<"$rules") == "$expected_input" ]] || good=false
    for i in "${!hook_chains[@]}"; do
        hook_is_second_and_unique "${hook_chains[$i]}" "${hook_targets[$i]}" <<<"$rules" || good=false
    done
    "$good" && return 0
    {
        printf '*filter\n:%s - [0:0]\n:%s - [0:0]\n' "$fwd" "$input"
        printf -- '-F %s\n-F %s\n%s\n%s\n' "$fwd" "$input" "$expected_fwd" "$expected_input"
        for i in "${!hook_chains[@]}"; do
            chain=${hook_chains[$i]}; target=${hook_targets[$i]}
            while IFS= read -r line; do
                if owned_hook "$line" "$chain" "$target"; then
                    printf -- '-D %s\n' "${line#-A }"
                fi
            done <<<"$rules"
            printf -- '-I %s 2 -m comment --comment %s -j %s\n' "$chain" "$TAG" "$target"
        done
        printf 'COMMIT\n'
    } | host_restore "$restore" || return 1
    # The primary guard is cooperative and always installs its anchor first.
    # Detect an external reorder during our snapshot/commit window and close.
    if ! rules=$(host_iptables "$command" -S); then
        deny_owned_chains "$restore" "$fwd" "$input" || log 'ERROR: failed to close owned chains'
        return 1
    fi
    for i in "${!hook_chains[@]}"; do
        if ! anchor_is_first_and_unique "${hook_chains[$i]}" "${hook_anchors[$i]}" <<<"$rules" ||
           ! hook_is_second_and_unique "${hook_chains[$i]}" "${hook_targets[$i]}" <<<"$rules"; then
            deny_owned_chains "$restore" "$fwd" "$input" || log 'ERROR: failed to close owned chains'
            return 1
        fi
    done
}
# END workstation firewall helpers

# shellcheck source=/dev/null
source /guard-runtime.sh
