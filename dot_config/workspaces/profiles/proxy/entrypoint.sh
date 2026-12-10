#!/usr/bin/env bash
# Xray accepts intercepted client traffic only after the guard and exit
# observer allow it. Only Xray can reach the pinned transport on the uplink.
set -euo pipefail

[[ ${WS_PROXY_FIXED_EGRESS:-} == 1 && ${WS_PROXY_REQUIRE_SEPARATE_UPLINK:-} == 1 &&
   ${WS_PROXY_GUARD_REQUIRED:-} == 1 ]] || {
    echo 'This image requires a managed isolated proxy stack' >&2
    exit 1
}

readonly PROXY_MODE=primary

# BEGIN fixed-egress profile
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

# shellcheck source=/dev/null
source /proxy-runtime.sh
