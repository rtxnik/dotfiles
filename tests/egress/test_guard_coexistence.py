"""Exercise actual firewall helpers against a file-backed fake iptables table.

No Docker, namespace, firewall command or production entrypoint is executed.
"""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

BASE = Path(__file__).resolve().parents[2] / "dot_config/workspaces/profiles/proxy"
shared = (BASE / "guard-runtime.sh").read_text().split("# BEGIN shared firewall helpers", 1)[1].split(
    "# END shared firewall helpers", 1)[0]
source = (BASE / "residential-guard.sh").read_text()
helpers = source.split("# BEGIN workstation firewall helpers", 1)[1].split(
    "# END workstation firewall helpers", 1)[0]
original = (BASE / "guard.sh").read_text()
original_helpers = original.split("# BEGIN workstation firewall helpers", 1)[1].split(
    "# END workstation firewall helpers", 1)[0]


def anchor(chain, target, quoted=False):
    tag = '"ws-fixed-egress-guard"' if quoted else "ws-fixed-egress-guard"
    return f"-A {chain} -m comment --comment {tag} -j {target}"


def own(chain, target):
    return f"-A {chain} -m comment --comment ws-residential-guard -j {target}"


def initial(family=4, quoted=False):
    fwd = "WS_EGRESS_FWD" if family == 4 else "WS_EGRESS_V6F"
    inp = "WS_EGRESS_INPUT" if family == 4 else "WS_EGRESS_V6I"
    lines = ["-P INPUT ACCEPT", "-P FORWARD DROP", "-P OUTPUT ACCEPT",
             f"-N {fwd}", f"-N {inp}"]
    if family == 4:
        lines += ["-N DOCKER-USER", anchor("DOCKER-USER", fwd, quoted), "-A DOCKER-USER -j RETURN"]
    lines += [anchor("FORWARD", fwd, quoted), "-A FORWARD -m conntrack --ctstate ESTABLISHED -j ACCEPT",
              anchor("INPUT", inp, quoted), "-A INPUT -i lo -j ACCEPT"]
    if family == 4:
        lines += [f"-A {fwd} -i br-ws-isolated -o br-ws-isolated -m physdev --physdev-is-bridged -j ACCEPT"]
    lines += [f"-A {fwd} -i br-ws-isolated -j DROP", f"-A {fwd} -o br-ws-isolated -j DROP",
              f"-A {inp} -i br-ws-isolated -j DROP"]
    return lines


def fake_restore(state, audit):
    # Interpret only the subset produced by the actual guard helper.
    lines = state.read_text().splitlines()
    payload = sys.stdin.read()
    with audit.open("a") as stream:
        stream.write(payload)
    assert payload.startswith("*filter\n") and payload.endswith("COMMIT\n")
    for line in payload.splitlines()[1:-1]:
        if line.startswith(":"):
            chain = line[1:].split()[0]
            if not any(x.startswith((f"-N {chain}", f"-P {chain} ")) for x in lines):
                lines.append("-N " + chain)
            continue
        tokens = shlex.split(line)
        action, chain = tokens[:2]
        if action == "-F":
            lines = [x for x in lines if not x.startswith(f"-A {chain} ")]
        elif action == "-D":
            target = ["-A", *tokens[1:]]
            matches = [i for i, x in enumerate(lines) if shlex.split(x) == target]
            assert matches, line
            del lines[matches[0]]
        elif action == "-I":
            position = int(tokens[2])
            rule = " ".join(["-A", chain, *tokens[3:]])
            indexes = [i for i, x in enumerate(lines) if x.startswith(f"-A {chain} ")]
            assert position <= len(indexes) + 1, line
            offset = indexes[position - 1] if position <= len(indexes) else indexes[-1] + 1
            lines.insert(offset, rule)
        elif action == "-A":
            lines.append(line)
        else:
            raise AssertionError(line)
    state.write_text("\n".join(lines) + "\n")


def run(root, family=4, old=False):
    env = dict(os.environ, STATE=str(root / "rules"), AUDIT=str(root / "audit"),
               PYTHON=sys.executable, TEST_FILE=str(Path(__file__).resolve()))
    prefix, bridge, tag = ("WS_EGRESS", "br-ws-isolated", "ws-fixed-egress-guard") if old else (
        "WS_RESIDENT", "br-ws-resid", "ws-residential-guard")
    setup = f'''
set -euo pipefail
CLIENT_BRIDGE={bridge}
TAG={tag}
ANCHOR_TAG=ws-fixed-egress-guard
ANCHOR_PREFIX=WS_EGRESS
V4_FWD={prefix}_FWD
V4_INPUT={prefix}_INPUT
V6_FWD={prefix}_V6F
V6_INPUT={prefix}_V6I
log() {{ printf '%s\\n' "$*" >&2; }}
host_iptables() {{ cat "$STATE"; }}
host_restore() {{ "$PYTHON" "$TEST_FILE" --fake-restore "$STATE" "$AUDIT"; }}
ensure_family {family} {'allow' if family == 4 else 'deny'}
'''
    return subprocess.run(["bash", "-c", shared + (original_helpers if old else helpers) + setup],
                          env=env, text=True, capture_output=True)


def table_rules(lines, chain):
    return [x for x in lines if x.startswith(f"-A {chain} ")]


def main():
    checks = 0
    with tempfile.TemporaryDirectory(prefix="workstation-guard-") as temporary:
        root = Path(temporary)
        state, audit = root / "rules", root / "audit"
        for family in [4, 6]:
            for quoted in [False, True]:
                baseline = initial(family, quoted)
                state.write_text("\n".join(baseline) + "\n")
                audit.write_text("")
                result = run(root, family)
                assert result.returncode == 0, result.stderr
                after = state.read_text().splitlines()
                suffixes = [("FORWARD", "FWD" if family == 4 else "V6F"),
                            ("INPUT", "INPUT" if family == 4 else "V6I")]
                if family == 4:
                    suffixes.append(("DOCKER-USER", "FWD"))
                for chain, suffix in suffixes:
                    rules = table_rules(after, chain)
                    assert rules[0] == anchor(chain, "WS_EGRESS_" + suffix, quoted)
                    assert rules[1] == own(chain, "WS_RESIDENT_" + suffix)
                assert all(x in after for x in baseline), "foreign rule was changed"
                if family == 6:
                    assert not any("WS_RESIDENT" in x and "ACCEPT" in x for x in after)
                first_audit = audit.read_text()
                assert run(root, family).returncode == 0
                assert audit.read_text() == first_audit, "new guard not idempotent"
                assert run(root, family, old=True).returncode == 0
                assert audit.read_text() == first_audit, "original guard fights new hook position"
                assert all(not x.startswith(("-F WS_EGRESS", "-D FORWARD -m comment --comment ws-fixed"))
                           for x in first_audit.splitlines())
                checks += 1

        # A duplicate own hook is repaired without touching the first anchor.
        state.write_text("\n".join(initial()) + "\n")
        audit.write_text("")
        assert run(root).returncode == 0
        with state.open("a") as stream:
            stream.write(own("FORWARD", "WS_RESIDENT_FWD") + "\n")
        assert run(root).returncode == 0
        assert table_rules(state.read_text().splitlines(), "FORWARD").count(own("FORWARD", "WS_RESIDENT_FWD")) == 1
        checks += 1

        # Starting from an open workstation gate, every invalid anchor closes
        # only owned chains and leaves every hook exactly where it was found.
        for problem in ["missing", "duplicate", "not-first", "wrong-target", "wrong-tag", "extra-wrong-target", "extra-wrong-tag", "missing-docker-user"]:
            state.write_text("\n".join(initial()) + "\n")
            audit.write_text("")
            assert run(root).returncode == 0
            lines = state.read_text().splitlines()
            target = anchor("FORWARD", "WS_EGRESS_FWD")
            if problem == "missing": lines.remove(target)
            elif problem == "duplicate": lines.append(target)
            elif problem == "not-first":
                lines.remove(target)
                lines.append(target)
            elif problem == "wrong-target": lines[lines.index(target)] = target.replace("WS_EGRESS_FWD", "OTHER")
            elif problem == "wrong-tag": lines[lines.index(target)] = target.replace("ws-fixed-egress-guard", "other-tag")
            elif problem == "extra-wrong-target": lines.append(target.replace("WS_EGRESS_FWD", "OTHER"))
            elif problem == "extra-wrong-tag": lines.append(target.replace("ws-fixed-egress-guard", "other-tag"))
            else: lines = [x for x in lines if x != "-N DOCKER-USER" and not x.startswith("-A DOCKER-USER ")]
            state.write_text("\n".join(lines) + "\n")
            audit.write_text("")
            result = run(root)
            assert result.returncode != 0, problem
            after = state.read_text().splitlines()
            for chain in ["FORWARD", "INPUT", "DOCKER-USER"]:
                assert table_rules(lines, chain) == table_rules(after, chain), problem
            assert not any("ACCEPT" in x for x in table_rules(after, "WS_RESIDENT_FWD")), problem
            assert "-I " not in audit.read_text() and "-D " not in audit.read_text(), problem
            checks += 1
    print(f"PASS: {checks} coexistence cases, original guard stability, own-only fail-closed updates; no real firewall commands")


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--fake-restore":
        fake_restore(Path(sys.argv[2]), Path(sys.argv[3]))
    else:
        main()
