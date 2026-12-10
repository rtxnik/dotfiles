#!/usr/bin/env bash
set -euo pipefail

case ${1:-} in
    primary) gateway=172.28.0.2; services='dev-network-guard and dev-proxy' ;;
    residential) gateway=172.30.0.2; services='dev-network-guard-residential and dev-proxy-residential' ;;
    *) printf '%s\n' 'Usage: network-ready.sh primary|residential' >&2; exit 2 ;;
esac

wait_seconds=${WS_EGRESS_WAIT_TIMEOUT:-60}
if [[ ! $wait_seconds =~ ^[1-9][0-9]?$ ]] || (( wait_seconds > 60 )); then
    printf '%s\n' 'WS_EGRESS_WAIT_TIMEOUT must be between 1 and 60 seconds' >&2
    exit 2
fi
for dependency in ip awk getent timeout; do
    command -v "$dependency" >/dev/null || { printf 'Network readiness requires %s\n' "$dependency" >&2; exit 1; }
done

printf 'Waiting for the %s proxy route and DNS\n' "$1" >&2
deadline=$((SECONDS + wait_seconds))
while (( SECONDS < deadline )); do
    if ip -4 route show default | awk -v gateway="$gateway" '
        { count++; if ($1 != "default" || $2 != "via" || $3 != gateway) bad=1 }
        END { exit !(count == 1 && !bad) }
    ' && awk '
        $1 == "nameserver" { count++; if ($2 != "1.1.1.1" || NF != 2) bad=1 }
        END { exit !(count == 1 && !bad) }
    ' /etc/resolv.conf; then
        remaining=$((deadline - SECONDS))
        (( remaining > 0 )) || break
        (( remaining <= 3 )) || remaining=3
        if timeout --signal=KILL "$remaining" getent -s dns ahostsv4 get.chezmoi.io >/dev/null 2>&1; then
            exit 0
        fi
    fi
    (( SECONDS < deadline )) && sleep 1
done
printf 'Proxy network was not ready. Check %s before retrying setup.\n' "$services" >&2
exit 1
