#!/usr/bin/env bash
# Xray accepts intercepted client traffic only after the guard and exit
# observer allow it. Only Xray can reach the pinned transport on the uplink.
set -euo pipefail

[[ ${WS_PROXY_FIXED_EGRESS:-} == 1 && ${WS_PROXY_REQUIRE_SEPARATE_UPLINK:-} == 1 &&
   ${WS_PROXY_GUARD_REQUIRED:-} == 1 ]] || {
    echo 'This image requires a managed isolated proxy stack' >&2
    exit 1
}

MARK=1
TABLE=100
PORT=12345
PRIVATE=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 127.0.0.0/8 169.254.0.0/16 224.0.0.0/4)

# BEGIN fixed-egress profile
# Keep the expected public exit separate from the server we dial. They may differ.
strict_public_ipv4() {
    local literal=$1 a b c d octet
    [[ $literal =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS=. read -r a b c d <<< "$literal"
    for octet in "$a" "$b" "$c" "$d"; do
        [[ $octet == 0 || $octet != 0* ]] && (( 10#$octet < 256 )) || return 1
    done
    # Exclude non-public, documentation and benchmarking ranges.
    (( a != 0 && a != 10 && a != 127 && a < 224 &&
       !(a == 100 && b >= 64 && b < 128) && !(a == 169 && b == 254) &&
       !(a == 172 && b >= 16 && b < 32) &&
       !(a == 192 && ((b == 0 && (c == 0 || c == 2)) || (b == 88 && c == 99) || b == 168)) &&
       !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
       !(a == 203 && b == 0 && c == 113) ))
}

# A literal-only profile needs just its exit IP. A DNS-named server also
# requires its preselected peer IP so Xray never bootstraps through host DNS.
strict_policy_pair() {
    jq -ser --arg profile "$2" '
        def ipv4_text: type == "string" and test("^[0-9.]+\\z");
        select(length == 1) | .[0] | select(type == "object") | .[$profile] |
        if ipv4_text then [., ""]
        elif type == "object" and keys == ["endpointIPv4", "exitIPv4"] and
             (.exitIPv4 | ipv4_text) and (.endpointIPv4 | ipv4_text)
        then [.exitIPv4, .endpointIPv4] else empty end | @tsv
    ' "$1"
}

# Prepare an Xray config in a trusted directory, and print only "IP protocol port".
# The source is never edited. Failure does not replace a previously prepared file.
strict_profile_config() (
    local input=$1 output=$2 expected_ip=$3 endpoint_pin=${4:-}
    local temp_dir peer proto port
    if ! strict_public_ipv4 "$expected_ip"; then
        echo 'fixed-egress: expected exit must be a public IPv4 literal' >&2
        return 1
    fi
    if [[ -n $endpoint_pin ]] && ! strict_public_ipv4 "$endpoint_pin"; then
        echo 'fixed-egress: endpoint pin must be a public IPv4 literal' >&2
        return 1
    fi
    umask 077
    temp_dir=$(mktemp -d -- "$(dirname -- "$output")/.fixed-egress.XXXXXXXX") || return 1
    trap 'rm -rf -- "$temp_dir"' EXIT
    # Construct only our transparent listener, a loopback-only health SOCKS
    # listener and the single tunnel. Never copy auxiliary source inbounds, DNS,
    # policy rules, balancers or direct outbounds.
    if ! jq -se --arg pin "$endpoint_pin" '
        def require($ok): if $ok then . else error("unsupported fixed-egress profile") end;
        def one: type == "array" and length == 1;
        def limited_keys($allowed): type == "object" and (keys - $allowed | length == 0);
        def port_ok: type == "number" and . == floor and . >= 1 and . <= 65535;
        def host_name:
            type == "string" and length > 0 and length <= 253 and
            test("[A-Za-z]") and
            (split(".") | all(.[]; length <= 63 and test("^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\\z")));
        def endpoint($original):
            if ($original | type) != "string" then error("missing address")
            elif ($original | test("^[0-9.]+\\z")) then
                require($pin == "" or $pin == $original) | $original
            else require($pin != "" and ($original | host_name)) | $pin end;
        def secure_name($old; $new):
            if $old != $new then
                if .security == "tls" and ((.tlsSettings.serverName // "") == "") then .tlsSettings.serverName = $old
                elif .security == "reality" and ((.realitySettings.serverName // "") == "") then .realitySettings.serverName = $old
                else . end |
                if .network == "ws" and ((.wsSettings.host // .wsSettings.headers.Host // "") == "") then .wsSettings.host = $old
                elif .network == "httpupgrade" and ((.httpupgradeSettings.host // "") == "") then .httpupgradeSettings.host = $old
                elif .network == "xhttp" and ((.xhttpSettings.host // "") == "") then .xhttpSettings.host = $old
                elif .network == "grpc" and ((.grpcSettings.authority // "") == "") then .grpcSettings.authority = $old
                else . end
            else . end;
        def tunnel:
            require(limited_keys(["tag","protocol","settings","streamSettings"])) |
            require((.streamSettings.tlsSettings // {}) | limited_keys(["serverName","fingerprint","alpn","pinnedPeerCertSha256","allowInsecure"])) |
            require((.streamSettings.tlsSettings.allowInsecure // false) == false) |
            if .protocol == "vless" then
                require(.settings | limited_keys(["vnext"])) |
                require(.settings.vnext | one) |
                .settings.vnext[0] as $v |
                require($v | limited_keys(["address","port","users"])) |
                require(($v.port | port_ok) and ($v.users | one)) |
                require($v.users[0].id | type == "string" and length > 0) |
                require(.streamSettings | limited_keys(["network","security","realitySettings","tlsSettings",
                                                        "tcpSettings","rawSettings","wsSettings","grpcSettings","httpupgradeSettings","xhttpSettings"])) |
                require(.streamSettings.network as $n | ["tcp","raw","ws","grpc","httpupgrade","xhttp"] | index($n) != null) |
                require(if .streamSettings.network == "xhttp" then
                    (.streamSettings.xhttpSettings | limited_keys(["mode","path","host"]) and
                     (.path | type == "string") and ((.host // "") | type == "string") and
                     ((.mode // "") as $m | ["","auto","stream-one","stream-up","packet-up"] | index($m) != null)) and
                    ((.streamSettings.tlsSettings.alpn // []) | all(.[]; startswith("h3") | not))
                    else .streamSettings.xhttpSettings == null end) |
                require(.streamSettings.security as $s | ["none","tls","reality"] | index($s) != null) |
                endpoint($v.address) as $ip | .settings.vnext[0].address = $ip |
                .streamSettings |= secure_name($v.address; $ip)
            else
                require(.settings | limited_keys(["version","address","port"])) |
                require(.settings.version == 2 and (.settings.port | port_ok)) |
                require(.streamSettings | limited_keys(["network","security","tlsSettings","hysteriaSettings","finalmask"])) |
                require(.streamSettings.network == "hysteria" and .streamSettings.security == "tls") |
                require(.streamSettings.hysteriaSettings | limited_keys(["version","auth","up","down","congestion"])) |
                require(.streamSettings.hysteriaSettings.version == 2 and
                        (.streamSettings.hysteriaSettings.auth | type == "string" and length > 0)) |
                .settings.address as $old | endpoint($old) as $ip | .settings.address = $ip |
                .streamSettings |= secure_name($old; $ip)
            end | .tag = "fixed-tunnel";
        require(one) | .[0] |
        require(.outbounds | type == "array" and all(.[];
            .protocol == "vless" or .protocol == "hysteria" or .protocol == "freedom" or .protocol == "blackhole")) |
        [.outbounds[] | select(.protocol == "vless" or .protocol == "hysteria")] | require(one) | .[0] | tunnel |
        {log: {loglevel: "warning"}, inbounds: [{
            tag: "transparent", port: 12345, protocol: "dokodemo-door",
            settings: {network: "tcp,udp", followRedirect: true},
            sniffing: {enabled: true, destOverride: ["http","tls","quic"]},
            streamSettings: {sockopt: {tproxy: "tproxy"}}
        }, {
            tag: "fixed-health", listen: "127.0.0.1", port: 10808, protocol: "socks",
            settings: {auth: "noauth", udp: false}
        }], outbounds: [.]}
    ' "$input" >"$temp_dir/config.json" 2>/dev/null; then
        echo 'fixed-egress: unsupported or ambiguous profile, transport, endpoint or port' >&2
        return 1
    fi
    if ! jq -er '.outbounds[0] | if .protocol == "vless" then
                     .settings.vnext[0] | [.address,"tcp",.port]
                 else .settings | [.address,"udp",.port] end | @tsv' \
              "$temp_dir/config.json" >"$temp_dir/peer"; then return 1; fi
    IFS=$'\t' read -r peer proto port < "$temp_dir/peer" || return 1
    if ! strict_public_ipv4 "$peer"; then
        echo 'fixed-egress: tunnel endpoint must be a public IPv4 literal' >&2
        return 1
    fi
    mv -fT -- "$temp_dir/config.json" "$output" || return 1
    printf '%s %s %s\n' "$peer" "$proto" "$port"
)
# END fixed-egress profile

# BEGIN fixed-egress network selection
strict_client_cidr() {
    local cidr=$1 address prefix a b c d octet value size
    [[ $cidr =~ ^[0-9.]+/([1-9]|[12][0-9]|3[0-2])$ ]] || return 1
    address=${cidr%/*}
    prefix=${cidr##*/}
    [[ $address =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS=. read -r a b c d <<< "$address"
    for octet in "$a" "$b" "$c" "$d"; do
        [[ $octet == 0 || $octet != 0* ]] && (( 10#$octet < 256 )) || return 1
    done
    value=$(( (10#$a << 24) + (10#$b << 16) + (10#$c << 8) + 10#$d ))
    size=$(( 1 << (32 - prefix) ))
    (( value % size == 0 ))
}

# Print only "subnet client-interface uplink-interface". The connected route
# identifies the client link independently of Docker's eth0/eth1 ordering.
# The kernel route to the pinned peer identifies the actual uplink. No DNS is
# needed and an absent/ambiguous route never opens the initial DROP firewall.
strict_network_interfaces() {
    local peer=$1
    local subnet=${WS_PROXY_CLIENT_SUBNET:-} routes client uplink ifc
    routes=$(ip -j -4 route show table all) || return 1
    strict_client_cidr "$subnet" || {
        echo 'fixed-egress: client subnet must be a canonical IPv4 CIDR (prefix 1-32)' >&2
        return 1
    }
    client=$(jq -er --arg subnet "$subnet" '[.[] | select(.dst == $subnet and
        .scope == "link" and .protocol == "kernel" and
        (.type // "unicast") == "unicast" and .gateway == null)] |
        select(length == 1) | .[0].dev | select(type == "string")' <<< "$routes") || {
        echo 'fixed-egress: client subnet has no unique connected kernel route' >&2
        return 1
    }
    uplink=$(ip -j -4 route get "$peer" | jq -er --arg peer "$peer" '
        select(length == 1) | .[0] |
        select(.dst == $peer and (.type // "unicast") == "unicast" and
               .multipath == null and .nexthops == null) |
        .dev | select(type == "string")') || {
        echo 'fixed-egress: pinned peer has no unambiguous uplink route' >&2
        return 1
    }
    for ifc in "$client" "$uplink"; do
        [[ $ifc != lo && $ifc =~ ^[a-zA-Z0-9_.-]{1,15}$ ]] || {
            echo 'fixed-egress: invalid client or uplink interface' >&2
            return 1
        }
    done
    if [[ $client == "$uplink" ]]; then
        echo 'fixed-egress: client and uplink interfaces must be separate' >&2
        return 1
    fi
    printf '%s %s %s\n' "$subnet" "$client" "$uplink"
}
# END fixed-egress network selection


fixed_policy=/etc/xray/fixed-egress.json
expected_file=/run/ws-fixed-egress.expected
ready_file=/run/ws-fixed-egress.ready
# BEGIN fixed-egress exit monitor
# Probe result: 0 = expected public IP; 1 = observer unavailable/invalid;
# 2 = a valid public IP that differs from the policy.
fixed_exit_matches() {
    local trace observed
    # The loopback SOCKS connection avoids relying on root self-TPROXY rerouting
    # during filter OUTPUT. Its sole outbound is still the pinned tunnel. An
    # empty --noproxy overrides environment bypasses, and the numeric HTTPS
    # origin needs no DNS. This verifies the tunnel/exit; a separate client
    # probe must verify the transparent datapath. Malformed replies, redirects,
    # TLS errors, timeouts or repeated ip= fields cannot open the gate.
    trace=$(curl --disable --proxy socks5h://127.0.0.1:10808 --noproxy '' -4fsS --max-time 5 --max-filesize 16384 \
        --write-out '\n%{http_code}' https://1.1.1.1/cdn-cgi/trace) || return 1
    [[ ${trace##*$'\n'} == 200 ]] || return 1
    observed=$(printf '%s\n' "$trace" | sed -n 's/^ip=//p')
    strict_public_ipv4 "$observed" || return 1
    if [[ $observed != "$1" ]]; then
        echo "fixed-egress: observed exit does not match policy" >&2
        return 2
    fi
    return 0
}

# A failed observer request is not evidence that the tunnel changed its exit.
# Its kernel-only egress restriction remains enforced regardless of this probe.
# Keep Xray alive so an established tunnel is not destroyed by observer outages.
fixed_monitor_step() {
    local probe_status
    if fixed_exit_matches "$1"; then
        if [[ ! -e $ready_file ]]; then
            if ! iptables -w 2 -C WS_FIXED_CLIENTS -j WS_GUARD_CLIENTS 2>/dev/null; then
                iptables -w 2 -A WS_FIXED_CLIENTS -j WS_GUARD_CLIENTS || return 1
            fi
            touch "$ready_file" || return 1
            echo 'fixed-egress: expected public exit restored; workspace gate open'
        fi
        return 0
    else
        probe_status=$?
    fi
    case $probe_status in
        1)
            echo 'fixed-egress: exit observer unavailable; keeping current gate state and pinned tunnel' >&2
            ;;
        2)
            rm -f -- "$ready_file" || return 1
            # Failure to close the firewall is fatal: the caller exits and its
            # cleanup terminates Xray instead of leaving a known wrong exit open.
            iptables -w 2 -F WS_FIXED_CLIENTS || return 1
            echo 'fixed-egress: unexpected public exit; workspace gate closed, waiting for recovery' >&2
            ;;
        *) return 1 ;;
    esac
}
# END fixed-egress exit monitor

case ${1:-} in
    --health)
        [[ -s $expected_file && -e $ready_file ]] || exit 1
        iptables -w 2 -C WS_GUARD_CLIENTS -j ACCEPT
        exit $?
        ;;
    --guard)
        case ${2:-} in
            allow)
                # Startup must have installed the input jump before allow.
                iptables -w 2 -S WS_GUARD_CLIENTS >/dev/null
                if iptables -w 2 -C WS_GUARD_CLIENTS -j ACCEPT; then exit 0; fi
                rules='-A WS_GUARD_CLIENTS -j ACCEPT'
                ;;
            deny) rules='' ;;
            *) exit 2 ;;
        esac
        # Empty chain returns to the built-in INPUT DROP policy.
        printf '*filter\n:WS_GUARD_CLIENTS - [0:0]\n-F WS_GUARD_CLIENTS\n%s\nCOMMIT\n' "$rules" |
            iptables-restore --wait 2 --noflush
        exit $?
        ;;
esac

source_config=/etc/xray/config.json
# Flush old ACCEPTs atomically. Keep incoming client packets blocked throughout
# config validation, daemon startup and exit verification, including restarts.
iptables-restore <<'RULES'
*filter
:INPUT DROP [0:0]
:OUTPUT DROP [0:0]
:FORWARD DROP [0:0]
:WS_FIXED_CLIENTS - [0:0]
:WS_GUARD_CLIENTS - [0:0]
COMMIT
RULES
rm -f -- "$expected_file" "$ready_file"
if [[ $(</proc/sys/net/ipv4/ip_forward) != 0 ||
      $(</proc/sys/net/ipv6/conf/all/disable_ipv6) != 1 ||
      $(</proc/sys/net/ipv6/conf/default/disable_ipv6) != 1 ]]; then
    echo 'fixed-egress: recreate with IP forwarding off and IPv6 disabled' >&2
    exit 1
fi
# Select the actual file once. A concurrent symlink switch cannot associate
# one profile's expected exit with another profile's credentials.
profile=default
if [[ -L $source_config ]]; then
    source_config=$(readlink -e -- "$source_config")
    profile="${source_config##*/}"
    [[ $profile == *.json ]] || { echo 'fixed-egress: invalid active profile' >&2; exit 1; }
    profile=${profile%.json}
fi
pins=$(strict_policy_pair "$fixed_policy" "$profile") || {
    echo 'fixed-egress: missing or invalid exit policy for active profile' >&2
    exit 1
}
IFS=$'\t' read -r expected endpoint_pin <<< "$pins"
# /run is root-owned. The derived file contains credentials and is read
# by the xray account only. The original bind mount stays read-only.
runtime_config=/run/ws-fixed-egress.xray.json
peer=$(strict_profile_config "$source_config" "$runtime_config" "$expected" "$endpoint_pin")
chgrp "$(id -g xray)" "$runtime_config"
chmod 0640 "$runtime_config"
read -r endpoint transport endpoint_port <<< "$peer"
selected_network=$(strict_network_interfaces "$endpoint") || exit 1
read -r client_subnet client_if uplink_if <<< "$selected_network"
xray_uid=$(id -u xray)

# Strict paths. Marked local traffic goes to the transparent listener. On
# the uplink only Xray can dial its exact peer; transparent sockets can send
# conntrack replies to workspace addresses only on the client interface.
# Port 53 on Docker's DNS
# stub may be DNAT'ed to an ephemeral port: block its address at all ports.
iptables-restore <<RULES
*filter
:INPUT DROP [0:0]
:OUTPUT DROP [0:0]
:FORWARD DROP [0:0]
:WS_FIXED_CLIENTS - [0:0]
:WS_GUARD_CLIENTS - [0:0]
-A INPUT -i lo -s 127.0.0.1 -d 127.0.0.1 -p tcp --dport 10808 -m conntrack --ctstate NEW,ESTABLISHED --ctdir ORIGINAL -j ACCEPT
-A INPUT -i lo -m mark --mark $MARK -j ACCEPT
-A INPUT -i lo -m conntrack --ctstate ESTABLISHED --ctdir REPLY -j ACCEPT
-A INPUT -i $uplink_if -s $endpoint -p $transport --sport $endpoint_port -m conntrack --ctstate ESTABLISHED --ctdir REPLY -j ACCEPT
-A INPUT -i $client_if -s $client_subnet -m mark --mark $MARK -j WS_FIXED_CLIENTS
-A OUTPUT -d 127.0.0.11 -j DROP
-A OUTPUT -o lo -s 127.0.0.1 -d 127.0.0.1 -p tcp --dport 10808 -m owner --uid-owner 0 -m conntrack --ctstate NEW,ESTABLISHED --ctdir ORIGINAL -j ACCEPT
-A OUTPUT -o lo -m mark --mark $MARK -j ACCEPT
-A OUTPUT -o lo -m conntrack --ctstate ESTABLISHED --ctdir REPLY -j ACCEPT
-A OUTPUT -o $uplink_if -m owner --uid-owner $xray_uid -d $endpoint -p $transport --dport $endpoint_port -j ACCEPT
-A OUTPUT -o $client_if -d $client_subnet -m conntrack --ctstate ESTABLISHED --ctdir REPLY -j ACCEPT
COMMIT
RULES
# External name lookups made by diagnostic tools now traverse TPROXY, even
# when Docker would otherwise supply its own host-backed resolver.
printf 'nameserver 1.1.1.1\n' >/etc/resolv.conf
printf '%s\n' "$expected" >"$expected_file"

# --- idempotent cleanup (Docker reuses the netns across restarts) ---
while iptables -t mangle -D PREROUTING -j XRAY      2>/dev/null; do :; done
while iptables -t mangle -D OUTPUT     -j XRAY_SELF 2>/dev/null; do :; done
while iptables -D INPUT -m mark --mark $MARK -j ACCEPT 2>/dev/null; do :; done
iptables -t mangle -F XRAY      2>/dev/null || true; iptables -t mangle -X XRAY      2>/dev/null || true
# DIVERT is referenced from XRAY, so it must be deleted after XRAY is gone.
iptables -t mangle -F DIVERT    2>/dev/null || true; iptables -t mangle -X DIVERT    2>/dev/null || true
iptables -t mangle -F XRAY_SELF 2>/dev/null || true; iptables -t mangle -X XRAY_SELF 2>/dev/null || true
ip rule del fwmark $MARK lookup $TABLE 2>/dev/null || true
ip route flush table $TABLE 2>/dev/null || true

# --- kernel preconditions for TPROXY: reverse-path filtering OFF and
#     route_localnet ON so marked, foreign-destined packets reach the local (lo)
#     transparent socket.
#
#     /proc/sys is mounted read-only inside a default container (runc's default
#     readonlyPaths), so these writes can fail with EROFS even when the values
#     are already correct: the proxy runtime supplies them declaratively via
#     `docker --sysctl` (see workspace-cli internal/docker/docker.go — note `lo`
#     pre-exists the sysctl pass so it needs explicit lo.* entries; links inherit
#     default.*). We therefore write best-effort and then ASSERT the effective
#     state, failing closed only when a value is genuinely wrong (a real
#     silent-drop risk), not merely because /proc/sys is read-only.
#
#     The ASSERT covers only interfaces the datapath uses (all/default/lo and
#     the selected client/uplink links).
#     Kernels with tunnel modules loaded (Docker Desktop VMs) auto-create
#     fallback devices (gre0, sit0, tunl0, erspan0, ...) in every netns BEFORE
#     docker applies --sysctl, so conf.default never reaches them; they carry no
#     traffic, so their values cannot break TPROXY. Asserting them bricked
#     startup on such hosts while CI (no tunnel modules) stayed green. ---
for f in /proc/sys/net/ipv4/conf/*/rp_filter;      do echo 0 2>/dev/null > "$f" || true; done
for f in /proc/sys/net/ipv4/conf/*/route_localnet; do echo 1 2>/dev/null > "$f" || true; done

sysctl_bad=""
sysctl_interfaces=(all default lo "$client_if" "$uplink_if")
for ifc in "${sysctl_interfaces[@]}"; do
    d="/proc/sys/net/ipv4/conf/$ifc"
    if [ ! -d "$d" ]; then
        sysctl_bad="${sysctl_bad} missing ${d#/proc/sys/}"
        continue
    fi
    [ "$(cat "$d/rp_filter")" = 0 ]      || sysctl_bad="${sysctl_bad} ${d#/proc/sys/}/rp_filter=$(cat "$d/rp_filter")(want 0)"
    [ "$(cat "$d/route_localnet")" = 1 ] || sysctl_bad="${sysctl_bad} ${d#/proc/sys/}/route_localnet=$(cat "$d/route_localnet")(want 1)"
    v6_value=$(cat "/proc/sys/net/ipv6/conf/$ifc/disable_ipv6" 2>/dev/null) || v6_value=missing
    [ "$v6_value" = 1 ] || sysctl_bad="${sysctl_bad} net/ipv6/conf/$ifc/disable_ipv6=$v6_value(want 1)"
done
if [ -n "$sysctl_bad" ]; then
    echo "ERROR: TPROXY sysctl preconditions unmet (read-only /proc/sys and not supplied via 'docker --sysctl'):${sysctl_bad}" >&2
    exit 1
fi
echo "tproxy sysctls verified (rp_filter=0, route_localnet=1 on ${sysctl_interfaces[*]})"

# --- policy routing: deliver marked, foreign-destined packets to the local TPROXY socket ---
ip rule add fwmark $MARK lookup $TABLE
ip route add local default dev lo table $TABLE

# --- mangle PREROUTING: TPROXY forwarded dev-container traffic ---
iptables -t mangle -N XRAY
for net in "${PRIVATE[@]}"; do iptables -t mangle -A XRAY -d "$net" -j RETURN; done
# Established flows already owned by a local transparent socket skip re-TPROXY,
# but they MUST keep the fwmark (canonical DIVERT pattern). A bare RETURN here
# strips the mark, so every packet after the first SYN misses the
# `fwmark lookup $TABLE` policy route and leaks out the default route to the
# real server -- the handshake never completes and forwarding is dead, while
# self-egress (marked per-packet in OUTPUT) stays green.
# Guarded: if the xt_socket module is unavailable the TCP jump is
# skipped and we fall back to plain TPROXY (still correct, TPROXY does its own
# socket lookup), never aborting startup; the unreferenced DIVERT chain is
# then harmless.
iptables -t mangle -N DIVERT
iptables -t mangle -A DIVERT -j MARK --set-mark $MARK
iptables -t mangle -A DIVERT -j ACCEPT
iptables -t mangle -A XRAY -p tcp -m socket --transparent -j DIVERT 2>/dev/null || true
# UDP must always reach TPROXY's listener lookup. A transparent, unconnected
# UDP reply socket can match xt_socket and steal later datagrams from port 12345.
# TCP's established-socket DIVERT remains necessary and is kept above.
iptables -t mangle -A XRAY -p tcp -j TPROXY --on-port $PORT --tproxy-mark $MARK
iptables -t mangle -A XRAY -p udp -j TPROXY --on-port $PORT --tproxy-mark $MARK
iptables -t mangle -A PREROUTING -j XRAY

# --- mangle OUTPUT: MARK the proxy's OWN egress (healthcheck + doctor probes)
#     so the existing fwmark policy route bounces it back through PREROUTING into
#     the SAME tproxy listener with the real destination preserved (no DNAT, no
#     loopback). Replaces nat OUTPUT REDIRECT, which DNAT'd self-egress to
#     127.0.0.1:12345 and tripped xray's loopback guard, and which (being a
#     nat/TCP-only helper) silently leaked the proxy's own UDP/QUIC egress. ---
iptables -t mangle -N XRAY_SELF
# Rule #1 (MUST be first): loop guard. xray's own tunnelled egress (uid xray) is
# exempt; the healthcheck/doctor probes run as ROOT (no USER directive in the
# image) so they are NOT exempt and ARE tunnelled — exactly the desired split.
iptables -t mangle -A XRAY_SELF -m owner --uid-owner xray -j RETURN
# Keep intra-container / LAN / loopback / DNS-to-resolver / management traffic
# direct. PRIVATE includes 127.0.0.0/8, so this loop also provides the
# CVE-2020-8558 (route_localnet) martian rail ahead of the MARK rules.
for net in "${PRIVATE[@]}"; do iptables -t mangle -A XRAY_SELF -d "$net" -j RETURN; done
iptables -t mangle -A XRAY_SELF -p tcp -j MARK --set-mark $MARK
iptables -t mangle -A XRAY_SELF -p udp -j MARK --set-mark $MARK
iptables -t mangle -A OUTPUT -j XRAY_SELF
# --- IPv6: this transparent proxy is IPv4-only. Fail closed so neither
#     forwarded nor the box's own IPv6 egress can leak around the v4 TPROXY
#     capture. Defense in depth: the IPv6 stack is disabled at container-create
#     via the HostConfig sysctl net.ipv6.conf.*.disable_ipv6=1 (ws-cli), and the
#     ip6tables FORWARD/OUTPUT DROP rules below are the belt on top. DROP rules
#     are load-bearing (no `|| true`); ACCEPT rules tighten-only (a failure makes
#     v6 MORE fail-closed) so they keep `|| true`. We only READ disable_ipv6 here
#     -- writing /proc/sys under `set -e` can EROFS-abort on a read-only mount. ---
v6_disabled=0
if [ "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null || echo 0)" = "1" ]; then
    v6_disabled=1
fi

if command -v ip6tables >/dev/null 2>&1; then
    # tighten-only ACCEPTs (loopback + reply traffic)
    ip6tables -C OUTPUT -o lo -j ACCEPT 2>/dev/null || ip6tables -I OUTPUT -o lo -j ACCEPT || true
    ip6tables -C OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null \
        || ip6tables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT || true
    # load-bearing DROPs: install idempotently; decide fatality by whether v6 is live
    if ! { ip6tables -C FORWARD -j DROP 2>/dev/null || ip6tables -I FORWARD -j DROP; } \
       || ! { ip6tables -C OUTPUT -j DROP 2>/dev/null || ip6tables -A OUTPUT -j DROP; }; then
        if [ "$v6_disabled" = "1" ]; then
            echo "WARN: ip6tables v6 DROP insert failed, but the IPv6 stack is disabled (disable_ipv6=1) -- still fail-closed" >&2
        else
            echo "ERROR: IPv6 is active but ip6tables FORWARD/OUTPUT DROP could not be installed -- refusing to start (v6 leak risk)" >&2
            exit 1
        fi
    fi
else
    if [ "$v6_disabled" = "1" ]; then
        echo "WARN: ip6tables absent; relying on disabled IPv6 stack (disable_ipv6=1) for fail-closed" >&2
    else
        echo "ERROR: ip6tables absent and IPv6 is active -- cannot fail-close v6 -- refusing to start" >&2
        exit 1
    fi
fi

# --- verify ---
iptables -t mangle -L XRAY -n >/dev/null 2>&1 && iptables -t mangle -L XRAY_SELF -n >/dev/null 2>&1 \
  && echo "iptables applied (mangle PREROUTING TPROXY + mangle OUTPUT MARK self-egress)" \
  || { echo "ERROR: iptables rules failed to apply" >&2; exit 1; }

# --- validate + start xray ---

if ! su -s /bin/sh xray -c 'exec xray run -test -c /run/ws-fixed-egress.xray.json' >/dev/null 2>&1; then
    echo 'fixed-egress: Xray rejected the generated configuration' >&2
    exit 1
fi
su -s /bin/sh xray -c 'exec xray run -c /run/ws-fixed-egress.xray.json' >/dev/null 2>&1 &
xray_pid=$!
close_gate() {
    rm -f -- "$ready_file" || true
    iptables -w 2 -F WS_FIXED_CLIENTS || true
    kill "$xray_pid" 2>/dev/null || true
    wait "$xray_pid" 2>/dev/null || true
}
trap close_gate EXIT
trap 'exit 1' TERM INT
# Until the observer confirms the expected exit, the input chain is empty.
# Keep Xray available to recover from observer or upstream outages.
while kill -0 "$xray_pid" 2>/dev/null; do
    fixed_monitor_step "$expected" || exit 1
    sleep 15 &
    wait "$!"
done
exit 1
