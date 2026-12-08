"""Exercise the real monitor functions with deterministic local command stubs.

No Docker, network or host firewall calls are made. The shell's curl and iptables
functions below replace those commands before the extracted code is evaluated.
"""
import pathlib
import subprocess
import tempfile


SOURCE = pathlib.Path(__file__).resolve().parents[2] / "dot_config/workspaces/profiles/proxy/proxy-runtime.sh"
source = SOURCE.read_text()
start = source.index("strict_public_ipv4() {")
public_ip_function = source[start:source.index("\n}\n", start) + 3]
start = source.index("# BEGIN fixed-egress exit monitor")
monitor_functions = source[start:source.index("# END fixed-egress exit monitor", start)]

test = r'''
set -euo pipefail
ready_file="$TEST_DIR/ready"
expected=8.8.8.8
CURL_STATUS=0
CURL_BODY=$'ip=8.8.8.8\n\n200'
RULES=1
ADDS=0
FLUSHES=0
KILLS=0
FAIL_FLUSH=0

curl() {
    printf '%s' "$CURL_BODY"
    return "$CURL_STATUS"
}
iptables() {
    [[ $1 == -w && $2 == 2 ]] || return 99
    shift 2
    case "$*" in
        '-C WS_FIXED_CLIENTS -j WS_GUARD_CLIENTS') [[ $RULES == 1 ]] ;;
        '-A WS_FIXED_CLIENTS -j WS_GUARD_CLIENTS') RULES=1; ADDS=$((ADDS + 1)) ;;
        '-F WS_FIXED_CLIENTS')
            [[ $FAIL_FLUSH == 0 ]] || return 1
            RULES=0; FLUSHES=$((FLUSHES + 1)) ;;
        *) printf 'Unexpected firewall command: %s\n' "$*" >&2; return 99 ;;
    esac
}
kill() { KILLS=$((KILLS + 1)); return 99; }
assert() { if ! "$@"; then printf 'Assertion failed: %s\n' "$*" >&2; exit 1; fi; }
probe_status() {
    local status
    if fixed_exit_matches "$expected"; then status=0; else status=$?; fi
    assert test "$status" = "$1"
}

# Every non-evidentiary response remains an observer failure, not a wrong exit.
probe_status 0
CURL_STATUS=28; probe_status 1
CURL_STATUS=0
CURL_BODY=$'ip=1.1.1.1\n\n503'; probe_status 1
CURL_BODY=$'ip=1.1.1.1\nip=8.8.8.8\n\n200'; probe_status 1
CURL_BODY=$'ip=not-an-ip\n\n200'; probe_status 1
CURL_BODY=$'ip=1.1.1.1\n\n200'; probe_status 2

# A transient observer outage cannot destroy a verified, usable tunnel.
touch "$ready_file"
CURL_STATUS=28
fixed_monitor_step "$expected"
assert test -e "$ready_file"
assert test "$RULES" = 1
assert test "$FLUSHES" = 0
assert test "$KILLS" = 0

# Positive evidence of the wrong exit closes the gate without killing Xray.
CURL_STATUS=0
fixed_monitor_step "$expected"
assert test ! -e "$ready_file"
assert test "$RULES" = 0
assert test "$FLUSHES" = 1
assert test "$KILLS" = 0

# Uncertainty after a wrong exit must never reopen that gate.
CURL_STATUS=28
fixed_monitor_step "$expected"
assert test ! -e "$ready_file"
assert test "$RULES" = 0
assert test "$ADDS" = 0

# Only a subsequent expected exit restores service; repeated success is inert.
CURL_STATUS=0
CURL_BODY=$'ip=8.8.8.8\n\n200'
fixed_monitor_step "$expected"
fixed_monitor_step "$expected"
assert test -e "$ready_file"
assert test "$RULES" = 1
assert test "$ADDS" = 1
assert test "$KILLS" = 0

# Malformed observer output cannot close a verified gate or reopen a closed one.
CURL_BODY=$'ip=garbage\n\n200'
fixed_monitor_step "$expected"
assert test -e "$ready_file"
rm "$ready_file"; RULES=0
fixed_monitor_step "$expected"
assert test ! -e "$ready_file"
assert test "$RULES" = 0

# A firewall-close failure is fatal to the monitor's caller, not ignored.
touch "$ready_file"; RULES=1; FAIL_FLUSH=1
CURL_BODY=$'ip=1.1.1.1\n\n200'
if fixed_monitor_step "$expected"; then
    printf 'Firewall failure was incorrectly ignored\n' >&2
    exit 1
fi
assert test ! -e "$ready_file"
assert test "$KILLS" = 0
printf 'PASS: observer classification, gate transitions, recovery, fatal firewall failure\n'
'''

with tempfile.TemporaryDirectory(prefix="exit-monitor-") as directory:
    # Assign the generated path through the environment, never shell interpolation.
    import os
    environment = dict(os.environ, TEST_DIR=directory)
    subprocess.run(
        ["bash", "-c", public_ip_function + "\n" + monitor_functions + "\n" + test],
        check=True, env=environment,
    )
