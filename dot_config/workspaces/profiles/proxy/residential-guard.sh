#!/usr/bin/env bash
# The guard may inspect/exec its selected DevPods; it never creates, stops,
# removes or reconnects a workspace. Kernel policies are confined to one bridge.
set -Eeuo pipefail
umask 077

readonly CLIENT_NETWORK=${WS_CLIENT_NETWORK:-ws-residential}
readonly CLIENT_BRIDGE=${WS_CLIENT_BRIDGE:-br-ws-resid}
readonly PROXY_IP=${WS_PROXY_IP:-172.30.0.2}
readonly PROXY_CONTAINER=${WS_PROXY_CONTAINER:-dev-proxy-residential}
readonly TARGET_DISCOVERY=${WS_TARGET_DISCOVERY:-devpod}
readonly CLIENT_SUBNET=172.30.0.0/16
readonly BRIDGE_IP=172.30.0.1
readonly PROXY_COMPONENT=residential-proxy
readonly INVENTORY_FILE=/run/managed-targets.json
readonly READY_FILE=/run/guard.ready
readonly SOCKET=/var/run/docker.sock
readonly API=http://localhost/v1.48
readonly CHAIN_PREFIX=${WS_CHAIN_PREFIX:-WS_RESIDENT}
readonly TAG=${WS_GUARD_TAG:-ws-residential-guard}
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

firewall() (
    exec 9>"$FIREWALL_LOCK"
    flock -x -w 10 9 && ensure_family "$@"
)

close_gate() {
    fail_ready
    set_proxy_gate deny || log 'ERROR: could not close proxy client gate'
    firewall 4 deny || log 'ERROR: could not enforce IPv4 deny-only policy'
}
on_exit() { close_gate; }

# This sidecar is confined to the new workstation network, never production.
[[ $CLIENT_NETWORK == ws-residential && $CLIENT_BRIDGE == br-ws-resid ]] || { log 'Refusing a non-workstation network/bridge'; exit 1; }
[[ $CHAIN_PREFIX == WS_RESIDENT && $TAG == ws-residential-guard ]] || { log 'Refusing non-workstation chain ownership'; exit 1; }
[[ $PROXY_CONTAINER != dev-proxy ]] || { log 'Refusing the production proxy'; exit 1; }
[[ $CLIENT_NETWORK =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || { log 'Invalid network name'; exit 1; }
[[ $PROXY_CONTAINER =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || { log 'Invalid proxy name'; exit 1; }
[[ $CLIENT_BRIDGE =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,14}$ ]] || { log 'Invalid bridge name'; exit 1; }
# The longest suffix is _INPUT (6 bytes); keep every chain <=28 bytes.
[[ $CHAIN_PREFIX =~ ^[A-Za-z][A-Za-z0-9_]{0,21}$ ]] || { log 'Invalid chain prefix (max 22 safe characters)'; exit 1; }
[[ $TAG =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$ ]] || { log 'Invalid guard tag (max 64 safe characters)'; exit 1; }
[[ $PROXY_IP =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { log 'Invalid proxy IP'; exit 1; }
[[ $TARGET_DISCOVERY == devpod ]] || { log 'Invalid target discovery mode'; exit 1; }
for dependency in curl jq nsenter iptables iptables-restore ip6tables ip6tables-restore flock; do
    command -v "$dependency" >/dev/null || { log "Missing dependency: $dependency"; exit 1; }
done
trap on_exit EXIT
trap 'exit 0' TERM INT
[[ -S $SOCKET ]] || { log 'Docker socket is unavailable'; exit 1; }
fail_ready

targets=()
target_records='[]'
declare -A applied=()
host_map=''
exec_request=''

validate_network() {
    local network
    network=$(api_get "/networks/$CLIENT_NETWORK") || return 1
    network_id=$(jq -er --arg bridge "$CLIENT_BRIDGE" --arg subnet "$CLIENT_SUBNET" --arg gateway "$BRIDGE_IP" '
        select(.Driver == "bridge" and .Internal == true and .EnableIPv6 == false and
          .EnableIPv4 != false and (.IPAM.Config | length) == 1 and
          .IPAM.Config[0].Subnet == $subnet and .IPAM.Config[0].Gateway == $gateway and
          .Options["com.docker.network.bridge.name"] == $bridge and
          .Options["com.docker.network.bridge.gateway_mode_ipv4"] == "isolated") |
        .Id | select(type == "string" and test("^[a-f0-9]{64}$"))
    ' <<<"$network") || { log 'Network is not the expected isolated internal bridge'; return 1; }
    network_members=$(jq -ce '.Containers // {} | select(type == "object")' <<<"$network") || return 1
}

# BEGIN target discovery helpers
# Labels identify a DevPod instance; neither label value nor container ID is
# required to remain unchanged when that workspace is recreated.
select_target_record() {
    jq -ce --arg id "$1" --arg network_id "$network_id" \
        --arg proxy_name "$PROXY_CONTAINER" \
        --argjson members "$network_members" '
        select(.Id == $id and .State.Running == true and .Name != ("/" + $proxy_name)) |
        (.Config.Labels // {}) as $labels |
        select(($labels["dev.containers.id"] | type == "string" and length > 0) and
               ($labels["devpod.user"] | type == "string" and length > 0)) |
        select((.NetworkSettings.Networks | type) == "object" and
               (.NetworkSettings.Networks | length) == 1) |
        (.NetworkSettings.Networks | to_entries[0].value) as $endpoint |
        select($endpoint.NetworkID == $network_id and
               ($endpoint.EndpointID | type == "string" and test("^[a-f0-9]{64}$")) and
               ($members[$id] != null) and
               ($endpoint.IPAddress | type == "string" and length > 0) and
               (($members[$id].IPv4Address | split("/")[0]) == $endpoint.IPAddress))
    '
}

discover_targets() {
    local candidates id source selected records=''
    candidates=$(jq -r 'keys[]' <<<"$network_members") || return 1
    targets=()
    while IFS= read -r id; do
        [[ -n $id ]] || continue
        [[ $id =~ ^[a-f0-9]{64}$ ]] || { log 'Skipping invalid candidate ID'; continue; }
        if ! source=$(api_get "/containers/$id/json"); then
            log "Skipping unavailable container ${id:0:12}; other workspaces remain connected"
            continue
        fi
        if selected=$(select_target_record "$id" <<<"$source"); then
            targets+=("$id")
            records+="$selected"$'\n'
        fi
    done <<<"$candidates"
    target_records=$(jq -cs '.' <<<"$records") || return 1
}

publish_target_inventory() {
    jq -c '[.[].Id]' <<<"$target_records" >"$INVENTORY_FILE.tmp" || return 1
    mv -f -- "$INVENTORY_FILE.tmp" "$INVENTORY_FILE" || return 1
}
# END target discovery helpers

prune_applied_cache() {
    local id
    for id in "${!applied[@]}"; do
        if ! jq -e --arg id "$id" 'any(.[]; .Id == $id)' <<<"$target_records" >/dev/null; then
            unset "applied[$id]"
        fi
    done
}

# BEGIN managed hosts helpers
# Only selected current workspaces and the named proxy contribute records.
# No Docker daemon DNS forwarding or external name lookup is involved.
build_host_map() {
    local id source raw sources='' expected_id next_map
    for id in "${targets[@]}" "$PROXY_CONTAINER"; do
        expected_id=$id
        [[ $id != "$PROXY_CONTAINER" ]] || expected_id=''
        if [[ $id == "$PROXY_CONTAINER" ]]; then
            if ! raw=$(api_get "/containers/$id/json"); then
                log 'Proxy temporarily unavailable for hosts inventory'
                continue
            fi
        else
            raw=$(jq -ce --arg id "$id" '.[] | select(.Id == $id)' <<<"$target_records") || continue
        fi
        source=$(jq -ce \
            --arg network_id "$network_id" --arg expected_id "$expected_id" \
            --arg proxy_name "$PROXY_CONTAINER" --argjson members "$network_members" '
            . as $container |
            if ($expected_id != "" and .Id != $expected_id) or
               ($expected_id == "" and .Name != ("/" + $proxy_name))
            then error("unexpected hosts source") else . end |
            [.NetworkSettings.Networks[]? | select(.NetworkID == $network_id)] as $endpoints |
            if ($endpoints | length) != 1 then
                if .State.Running then error("hosts source missing expected network") else null end
            elif ($endpoints[0].IPAddress // "") == "" then
                if .State.Running then error("running hosts source missing address") else null end
            else $endpoints[0] as $endpoint | {
                id: .Id, ip: $endpoint.IPAddress,
                names: ([.Name | ltrimstr("/")] + ($endpoint.DNSNames // []) + ($endpoint.Aliases // []))
            } end |
            select(. != null and $members[.id] != null and
                (($members[.id].IPv4Address | split("/")[0]) == .ip))
        ' <<<"$raw") || { log "Skipping stale hosts source ${id:0:12}"; continue; }
        sources+="$source"$'\n'
    done
    next_map=$(jq -ser --argjson members "$network_members" '
        def ipv4:
            type == "string" and test("^([0-9]{1,3}\\.){3}[0-9]{1,3}$") and
            (split(".") | all(.[]; (. == "0" or (startswith("0") | not)) and (tonumber < 256)));
        def hostname:
            type == "string" and length > 0 and length <= 253 and
            (split(".") | all(.[]; length > 0 and length <= 63 and
                test("^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?$")));
        [.[] | select(. != null) |
            . as $source | ($members[.id] // null) as $member |
            if (.ip | ipv4) and $member != null and
               (($member.IPv4Address // "" | split("/")[0]) == .ip)
            then . else error("hosts address is not on the validated client network") end |
            .names[] | select(type == "string") | ascii_downcase |
            select(hostname) | {ip: $source.ip, name: .}] |
        unique_by([.ip, .name]) | sort_by([.ip, .name]) |
        group_by(.ip) | map(.[0].ip + " " + (map(.name) | join(" "))) | join("\n")
    ' <<<"$sources") || { log 'Invalid managed hosts address or name map'; return 1; }
    host_map=$next_map
}

# Emit a POSIX shell script, not execute it here. It writes the existing bind
# mounted hosts inode in place, preserving all lines outside our marked block.
# The optional first argument exists for isolated file tests; production passes
# no argument and always updates /etc/hosts.
render_hosts_update() {
    cat <<'SCRIPT'
hosts_file=${1:-/etc/hosts}
[ -f "$hosts_file" ] && [ ! -L "$hosts_file" ] || { echo 'Unsafe hosts file' >&2; exit 1; }
umask 077
hosts_tmp=$(mktemp -d)
trap 'rm -rf -- "$hosts_tmp"' EXIT
cp -- "$hosts_file" "$hosts_tmp/original"
cat >"$hosts_tmp/map" <<'WS_EGRESS_HOSTS_MAP'
SCRIPT
    printf '%s\n' "$host_map"
    cat <<'SCRIPT'
WS_EGRESS_HOSTS_MAP
awk -v begin='# BEGIN ws-egress managed hosts' -v end='# END ws-egress managed hosts' '
FILENAME == ARGV[1] {
    if ($0 == begin) { if (inside) { bad=1; exit 42 }; inside=1; next }
    if ($0 == end) { if (!inside) { bad=1; exit 42 }; inside=0; next }
    if (!inside) {
        print
        if ($1 ~ /^[0-9A-Fa-f:.]+$/) for (i=2; i<=NF; i++) {
            if ($i ~ /^#/) break
            existing[tolower($i)]=1
        }
    }
    next
}
FILENAME == ARGV[2] {
    if (inside) { bad=1; exit 42 }
    names=""
    for (i=2; i<=NF; i++) if (!existing[tolower($i)]) names=names " " $i
    if (names != "") {
        if (!started) { print begin; started=1 }
        print $1 names
    }
}
END {
    if (bad || inside) exit 42
    if (!started) print begin
    print end
}' "$hosts_tmp/original" "$hosts_tmp/map" >"$hosts_tmp/updated" || {
    echo 'Malformed managed hosts block; original left intact' >&2; exit 1;
}
cmp -s -- "$hosts_file" "$hosts_tmp/original" || { echo 'Hosts changed concurrently; retry later' >&2; exit 1; }
if ! cmp -s -- "$hosts_file" "$hosts_tmp/updated"; then
    cat "$hosts_tmp/updated" >"$hosts_file"
fi
SCRIPT
}

build_exec_request() {
    local script
    script=$(render_hosts_update; printf '\nip -4 route replace default via %s\nprintf '\''nameserver 1.1.1.1\\n'\'' > /etc/resolv.conf\n' "$PROXY_IP") || return 1
    exec_request=$(jq -cn --arg script "$script" '{
        AttachStdout: true, AttachStderr: true, Tty: false, User: "0",
        Privileged: false, Cmd: ["/bin/sh", "-eu", "-c", $script]
    }') || return 1
}
# END managed hosts helpers

target_signature() {
    jq -er --arg network_id "$network_id" --arg host_map "$host_map" '
        select(.State.Running == true) |
        .NetworkSettings.Networks as $networks |
        select(($networks | length) == 1) |
        ($networks | to_entries[0].value) as $endpoint |
        select($endpoint.NetworkID == $network_id and
          ($endpoint.EndpointID | type == "string" and test("^[a-f0-9]{64}$"))) |
        [.State.StartedAt, $endpoint.EndpointID, $network_id, $host_map] | @tsv
    '
}

# BEGIN managed Docker exec
run_docker_exec() {
    local id=$1 request=$2 exec_info exec_id result
    exec_info=$(api_post "/containers/$id/exec" "$request") || return 1
    exec_id=$(jq -er '.Id | select(type == "string" and test("^[a-f0-9]{64}$"))' <<<"$exec_info") || return 1
    api_post "/exec/$exec_id/start" '{"Detach":false,"Tty":false}' >/dev/null || return 1
    result=$(api_get "/exec/$exec_id/json") || return 1
    jq -e '.Running == false and .ExitCode == 0' <<<"$result" >/dev/null
}

set_proxy_gate() {
    local mode=$1 source id request
    if ! source=$(api_get "/containers/$PROXY_CONTAINER/json" 2>/dev/null); then
        # The primary guard also provides anchors on a residential-only host.
        return 0
    fi
    if jq -e '.State.Running == false' <<<"$source" >/dev/null; then return 0; fi
    id=$(jq -er --arg name "/$PROXY_CONTAINER" --arg component "$PROXY_COMPONENT" '
        select(.Name == $name and .State.Running == true and
            .Config.Labels["ws.egress.contract"] == "1" and
            .Config.Labels["ws.egress.component"] == $component) |
        .Id | select(type == "string" and test("^[a-f0-9]{64}$"))
    ' <<<"$source") || return 1
    request=$(jq -cn --arg mode "$mode" '{
        AttachStdout: true, AttachStderr: true, User: "0", Privileged: false,
        Cmd: ["/entrypoint.sh", "--guard", $mode]
    }') || return 1
    run_docker_exec "$id" "$request"
}
# END managed Docker exec

configure_target() {
    local id=$1 inspect running signature after pid
    inspect=$(api_get "/containers/$id/json") || return 1
    running=$(jq -er '.State.Running | if type == "boolean" then tostring else error("invalid state") end' <<<"$inspect") || return 1
    if [[ $running == false ]]; then
        unset "applied[$id]"
        return 0
    fi
    signature=$(target_signature <<<"$inspect") || {
        log "Container ${id:0:12} is not attached exclusively to the expected internal network"
        return 1
    }
    pid=$(jq -er '.State.Pid | select(type == "number" and . >= 2 and . == floor)' <<<"$inspect") || return 1
    if ! nsenter --target "$pid" --net -- iptables -w 2 -C OUTPUT -d 127.0.0.11 -j DROP 2>/dev/null; then
        nsenter --target "$pid" --net -- iptables -w 2 -I OUTPUT 1 -d 127.0.0.11 -j DROP || return 1
    fi
    [[ ${applied[$id]:-} == "$signature" ]] && return 0
    run_docker_exec "$id" "$exec_request" || {
        log "Route/DNS/hosts update failed for ${id:0:12}"
        return 1
    }
    # Do not cache success across a simultaneous restart or network reconnect.
    after=$(api_get "/containers/$id/json") || return 1
    [[ $(target_signature <<<"$after") == "$signature" ]] || return 1
    applied[$id]=$signature
    log "Configured route/DNS/hosts for ${id:0:12}"
}

cycle() {
    local id
    validate_network || return 1
    # IPv6 is never opened, including layer-2 forwarding.
    firewall 6 deny || return 1
    discover_targets || return 1
    prune_applied_cache
    publish_target_inventory || log 'Could not publish current target inventory'
    if build_host_map && build_exec_request; then
        for id in "${targets[@]}"; do
            configure_target "$id" || log "Could not configure ${id:0:12}; retrying without interrupting other workspaces"
        done
    else
        log 'Hosts update unavailable; preserving existing workspace configuration'
    fi
    # Revalidate after exec calls before permitting layer-2 client traffic.
    validate_network || return 1
    firewall 4 allow || return 1
    set_proxy_gate allow || return 1
    date +%s >"$READY_FILE.tmp" || return 1
    mv -f -- "$READY_FILE.tmp" "$READY_FILE" || return 1
}

close_gate
while :; do
    if ! cycle; then
        log 'Validation/update failed; keeping client gate closed'
        close_gate
    fi
    sleep "$POLL_SECONDS" &
    wait "$!" || true
done
