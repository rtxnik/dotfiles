#!/usr/bin/env bash
# Xray accepts intercepted client traffic only after the guard and exit
# observer allow it. Only Xray can reach the pinned transport on the uplink.
set -euo pipefail

[[ ${WS_PROXY_FIXED_EGRESS:-} == 1 && ${WS_PROXY_REQUIRE_SEPARATE_UPLINK:-} == 1 &&
   ${WS_PROXY_GUARD_REQUIRED:-} == 1 ]] || {
    echo 'This image requires a managed isolated proxy stack' >&2
    exit 1
}

readonly PROXY_MODE=residential

# BEGIN fixed-egress profile
# Prepare an Xray config in a trusted directory, and print only "IP protocol port".
# The source is never edited. Failure does not replace a previously prepared file.
strict_profile_config() (
    local input=$1 output=$2 expected_ip=$3 endpoint_pin=${4:-}
    strict_public_ipv4 "$expected_ip" && strict_public_ipv4 "$endpoint_pin" || {
        echo 'residential: invalid exit or endpoint pin' >&2; return 1;
    }
    strict_public_ipv4 "${WS_SOCKS_UDP_RELAY_IPV4:-}" || {
        echo 'residential: a public UDP relay pin is required' >&2; return 1;
    }
    umask 077
    local temp_dir
    temp_dir=$(mktemp -d -- "$(dirname -- "$output")/.residential.XXXXXXXX") || return 1
    trap 'rm -rf -- "$temp_dir"' EXIT
    if ! jq -se --arg pin "$endpoint_pin" '
        def require($ok): if $ok then . else error("invalid residential SOCKS profile") end;
        require(length == 1) | .[0] |
        require(type == "object" and keys == ["outbound"]) |
        .outbound |
        require(type == "object" and keys == ["protocol","settings"]) |
        require(.protocol == "socks") |
        require(.settings | type == "object" and keys == ["address","pass","port","user"]) |
        require(.settings.address == $pin) |
        require(.settings.port | type == "number" and . == floor and . >= 1 and . <= 65535) |
        require(.settings.user | type == "string" and length > 0) |
        require(.settings.pass | type == "string" and length > 0) |
        .tag = "residential" |
        {log: {loglevel:"warning"},
        dns: {servers:["tcp://1.1.1.1"],queryStrategy:"UseIP",disableFallback:true,tag:"dns-tcp"},
        routing: {domainStrategy:"AsIs",rules:[
            {type:"field",inboundTag:["dns-tcp"],outboundTag:"residential"},
            {type:"field",inboundTag:["transparent"],network:"tcp,udp",port:"53",outboundTag:"dns-out"}
        ]},
        inbounds: [{
            tag:"transparent", port:12345, protocol:"dokodemo-door",
            settings:{network:"tcp,udp",followRedirect:true},
            sniffing:{enabled:true,destOverride:["http","tls","quic"]},
            streamSettings:{sockopt:{tproxy:"tproxy"}}
        },{
            tag:"fixed-health",listen:"127.0.0.1",port:10808,protocol:"socks",
            settings:{auth:"noauth",udp:false}
        }],outbounds:[.,{
            tag:"dns-out",protocol:"dns",
            settings:{network:"tcp",address:"1.1.1.1",port:53,nonIPQuery:"skip"},
            proxySettings:{tag:"residential"}
        }]}
    ' "$input" >"$temp_dir/config.json" 2>/dev/null; then
        echo 'residential: invalid SOCKS profile' >&2; return 1
    fi
    mv -fT -- "$temp_dir/config.json" "$output" || return 1
    jq -er '.outbounds[0].settings | [.address,"tcp",.port] | @tsv' "$output"
)
# END fixed-egress profile

# shellcheck source=/dev/null
source /proxy-runtime.sh
