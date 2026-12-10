"""Local Docker-API fixtures test the actual guard's dynamic discovery helpers.

No Docker or network calls are made. The shell's api_get returns fixture JSON;
the actual cycle function is also exercised with a failed target update.
"""
import copy
import json
import os
import pathlib
import subprocess
import tempfile


BASE = pathlib.Path(__file__).resolve().parents[2] / "dot_config/workspaces/profiles/proxy"
source = (BASE / "guard-runtime.sh").read_text()
helpers = source.split("# BEGIN target discovery helpers", 1)[1].split(
    "# END target discovery helpers", 1
)[0]
start = source.index("cycle() {")
cycle = source[start:source.index("\n}\n", start) + 3]
NETWORK = "f0" * 32
OLD, NEW, SECOND, FOREIGN, PROXY = [letter * 64 for letter in "abcde"]


def container(cid, *, name=None, labels=True, running=True, second_network=False):
    result = {
        "Id": cid,
        "Name": "/" + (name or "workspace-" + cid[0]),
        "State": {"Running": running},
        "Config": {"Labels": {
            "dev.containers.id": "new-generation-" + cid[0],
            "devpod.user": "root",
        } if labels else {}},
        "NetworkSettings": {"Networks": {"ws-proxy": {
            "NetworkID": NETWORK,
            "EndpointID": "12" * 32,
            "IPAddress": "172.28.0." + str(3 + ord(cid[0]) - ord("a")),
        }}},
    }
    if second_network:
        result["NetworkSettings"]["Networks"]["outside"] = {"NetworkID": "34" * 32}
    return result


def case(records, expected, *, missing=(), nonmembers=()):
    members = {}
    responses = {}
    for record in records:
        cid = record["Id"]
        address = record["NetworkSettings"]["Networks"]["ws-proxy"]["IPAddress"]
        members[cid] = {"IPv4Address": address + "/16"}
        responses["/containers/" + cid + "/json"] = record
    for cid in missing:
        members[cid] = {"IPv4Address": "172.28.0.250/16"}
    for record in nonmembers:
        responses["/containers/" + record["Id"] + "/json"] = record
    return {"members": members, "responses": responses, "expected": sorted(expected)}


cases = [
    # A recreated workspace has a different Docker ID and a new label value.
    case([container(OLD)], [OLD]),
    case([container(NEW)], [NEW]),
    case([container(NEW), container(SECOND)], [NEW, SECOND]),
    case([container(SECOND)], [SECOND]),
    case([], []),
    case([container(NEW, running=False)], []),
    # Foreign and dual-network containers are never selected for exec.
    case([container(NEW), container(FOREIGN, labels=False)], [NEW]),
    case([container(NEW), container(FOREIGN, second_network=True)], [NEW]),
    case([container(NEW), container(PROXY, name="dev-proxy")], [NEW]),
    # Disappearance between network snapshot and inspect is a normal race.
    case([container(NEW)], [NEW], missing=[OLD]),
    # Even a valid DevPod outside the current network is not considered.
    case([container(NEW)], [NEW], nonmembers=[container(SECOND)]),
]
one_label = container(FOREIGN)
del one_label["Config"]["Labels"]["devpod.user"]
cases.append(case([container(NEW), one_label], [NEW]))
wrong_network = container(FOREIGN)
wrong_network["NetworkSettings"]["Networks"]["ws-proxy"]["NetworkID"] = "56" * 32
cases.append(case([container(NEW), wrong_network], [NEW]))
wrong_identity = case([container(NEW)], [])
wrong_identity["responses"]["/containers/" + NEW + "/json"]["Id"] = SECOND
cases.append(wrong_identity)

shell = r'''
set -euo pipefail
network_id="$TEST_NETWORK"
PROXY_CONTAINER=dev-proxy
INVENTORY_FILE="$TEST_DIR/managed-targets.json"
READY_FILE="$TEST_DIR/guard.ready"
log() { printf '%s\n' "$*" >&2; }
api_get() {
    jq -ce --arg path "$1" '.responses[$path] // error("simulated missing container")' "$SCENARIO"
}
count=0
for SCENARIO in "$TEST_DIR"/case*.json; do
    network_members=$(jq -c '.members' "$SCENARIO")
    discover_targets
    actual=$(jq -c '[.[].Id] | sort' <<<"$target_records")
    expected=$(jq -c '.expected' "$SCENARIO")
    if [[ $actual != "$expected" ]]; then
        printf 'Wrong discovery for %s: %s, expected %s\n' "$SCENARIO" "$actual" "$expected" >&2
        exit 1
    fi
    publish_target_inventory
    [[ $(jq -c 'sort' "$INVENTORY_FILE") == "$expected" ]]
    count=$((count + 1))
done

# Exercise the real cycle: one target's exec failure must not close networking
# for its healthy peer. Infrastructure validation errors still fail the cycle.
NETWORK_OK=1
firewall_calls=''
configured=''
validate_network() { [[ $NETWORK_OK == 1 ]]; }
firewall() { firewall_calls+="$1:$2;"; }
set_proxy_gate() { firewall_calls+="proxy:$1;"; }
discover_targets() { targets=(healthy failed); target_records='[{"Id":"healthy"},{"Id":"failed"}]'; }
prune_applied_cache() { :; }
build_host_map() { return 0; }
build_exec_request() { return 0; }
configure_target() {
    if [[ $1 == failed ]]; then return 1; fi
    configured+="$1;"
}
cycle
[[ $firewall_calls == '6:deny;4:allow;proxy:allow;' ]]
[[ $configured == 'healthy;' && -s $READY_FILE ]]
NETWORK_OK=0
firewall_calls=''
if cycle; then
    printf 'Invalid network was incorrectly accepted\n' >&2
    exit 1
fi
[[ -z $firewall_calls ]]
printf 'PASS: %s discovery fixtures, atomic inventory, per-target failure isolation, critical network rejection\n' "$count"
'''

# Restore the real Docker GET and gate code after the isolated discovery cases.
api = source[source.index("api_get() {"):source.index("api_post() {")]
gate = source[source.index("set_proxy_gate() {"):source.index("# END managed Docker exec")]
gate_cases = r'''
NETWORK_OK=1
SOCKET=unused
API=http://localhost
PROXY_COMPONENT=primary-proxy
curl() {
    case $reply in
        missing) printf '{}\n404' ;;
        timeout) return 28 ;;
        error) printf '{}\n503' ;;
        malformed) printf '{}\n200' ;;
        running) printf '{"Id":"%064d","Name":"/dev-proxy","State":{"Running":true},"Config":{"Labels":{"ws.egress.contract":"1","ws.egress.component":"primary-proxy"}}}\n200' 1 ;;
    esac
}
run_docker_exec() {
    [[ $(jq -c '.Cmd' <<<"$2") == '["/entrypoint.sh","--guard","allow"]' ]] || return 1
    sent=true
}
for reply in missing running timeout error malformed; do
    sent=false
    rm -f "$READY_FILE"
    if cycle; then
        [[ $reply == missing || $reply == running ]]
        [[ -s $READY_FILE ]]
    else
        [[ $reply == timeout || $reply == error || $reply == malformed ]]
        [[ ! -e $READY_FILE ]]
    fi
    if [[ $reply == running ]]; then "$sent"; else ! "$sent" || exit 1; fi
done
printf 'PASS: guard startup before proxy creation, running proxy, failed and malformed inspect responses\n'
'''

with tempfile.TemporaryDirectory(prefix="guard-discovery-") as temporary:
    root = pathlib.Path(temporary)
    for index, fixture in enumerate(cases):
        (root / f"case{index:02}.json").write_text(json.dumps(copy.deepcopy(fixture)))
    environment = dict(os.environ, TEST_DIR=temporary, TEST_NETWORK=NETWORK)
    subprocess.run(["bash", "-c", "\n".join([helpers, cycle, shell, api, gate, gate_cases])],
                   check=True, env=environment)
