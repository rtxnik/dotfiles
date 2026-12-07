"""Synthetic, local-only checks of the residential profile normalizer.

Only the three pure functions between the profile markers are evaluated.
No entrypoint, Docker operation, firewall command, socket or real credentials.
"""
import copy
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


RECIPE = Path(__file__).resolve().parents[2] / "dot_config/workspaces/profiles/proxy"
SOURCE = (RECIPE / "residential-entrypoint.sh").read_text()
RUNTIME = (RECIPE / "proxy-runtime.sh").read_text()
FUNCTIONS = RUNTIME.split("# BEGIN shared profile helpers", 1)[1].split(
    "# END shared profile helpers", 1)[0] + SOURCE.split("# BEGIN fixed-egress profile", 1)[1].split(
    "# END fixed-egress profile", 1)[0]
VALID = {'outbound': {'protocol': 'socks', 'settings': {
    'address': '8.8.8.8', 'port': 1080,
    'user': 'synthetic-user', 'pass': 'synthetic-password',
}}}


def changed(*keys, value):
    result = copy.deepcopy(VALID)
    target = result
    for key in keys[:-1]:
        target = target[key]
    target[keys[-1]] = value
    return result


def assert_dns_routing(config, name):
    # Both built-in A/AAAA lookups and other forwarded DNS types must use the
    # residential outbound; neither path may dial a local/direct resolver.
    assert config['dns'] == {
        'servers': ['tcp://1.1.1.1'], 'queryStrategy': 'UseIP',
        'disableFallback': True, 'tag': 'dns-tcp',
    }, name
    assert config['routing'] == {
        'domainStrategy': 'AsIs', 'rules': [
            {'type': 'field', 'inboundTag': ['dns-tcp'], 'outboundTag': 'residential'},
            {'type': 'field', 'inboundTag': ['transparent'], 'network': 'tcp,udp',
             'port': '53', 'outboundTag': 'dns-out'},
        ],
    }, name
    assert config['outbounds'][0]['tag'] == 'residential', name
    assert config['outbounds'][0]['protocol'] == 'socks', name
    assert config['outbounds'][1] == {
        'tag': 'dns-out', 'protocol': 'dns',
        'settings': {'network': 'tcp', 'address': '1.1.1.1', 'port': 53,
                     'nonIPQuery': 'skip'},
        'proxySettings': {'tag': 'residential'},
    }, name
    assert len(config['outbounds']) == 2, name
    assert '+local://' not in json.dumps(config), name
    assert not any(out['protocol'] == 'freedom' for out in config['outbounds']), name


def case(name, value, *, valid=False, endpoint='8.8.8.8',
         relay='9.9.9.9', expected='1.1.1.1', raw=False):
    with tempfile.TemporaryDirectory(prefix='residential-profile-') as tmp:
        root = Path(tmp)
        bindir = root / 'bin'
        bindir.mkdir()
        # Production uses GNU mv -fT. Emulate only its checked exact invocation
        # so the same function can be exercised on a macOS development host.
        mover = bindir / 'mv'
        mover.write_text(f'#!{sys.executable}\n' +
                        'import os,sys\n'
                        'assert sys.argv[1:3] == ["-fT", "--"]\n'
                        'assert len(sys.argv) == 5\n'
                        'os.replace(sys.argv[3], sys.argv[4])\n')
        mover.chmod(0o700)
        incoming, outgoing = root / 'in.json', root / 'out.json'
        incoming.write_text(value if raw else json.dumps(value))
        original = 'unchanged prior output\n'
        outgoing.write_text(original)
        env = dict(os.environ, PATH=str(bindir) + ':' + os.environ['PATH'],
                   WS_SOCKS_UDP_RELAY_IPV4=relay)
        script = 'set -euo pipefail\n' + FUNCTIONS + '\nstrict_profile_config "$@"\n'
        result = subprocess.run(['bash', '-c', script, 'normalizer', str(incoming),
                                 str(outgoing), expected, endpoint],
                                cwd=root, env=env, text=True, capture_output=True,
                                timeout=5)
        assert (result.returncode == 0) == valid, (name, result.returncode, result.stderr)
        assert 'synthetic-password' not in result.stdout + result.stderr, name
        assert 'synthetic-user' not in result.stdout + result.stderr, name
        assert not list(root.glob('.residential.*')), name
        if valid:
            config = json.loads(outgoing.read_text())
            assert list(config) == ['log', 'dns', 'routing', 'inbounds', 'outbounds'], name
            assert_dns_routing(config, name)
            outbound = config['outbounds'][0]
            assert outbound['protocol'] == 'socks', name
            assert outbound['settings'] == value['outbound']['settings'], name
            assert result.stdout == '8.8.8.8\ttcp\t1080\n', name
            assert not result.stderr, name
            assert stat.S_IMODE(outgoing.stat().st_mode) == 0o600, name
            assert config['inbounds'][0]['settings']['network'] == 'tcp,udp', name
            assert config['inbounds'][1]['listen'] == '127.0.0.1', name
            assert not (root / 'SHOULD_NOT_EXIST').exists(), name
            if len(sys.argv) == 3 and sys.argv[1] == "--xray":
                parsed = subprocess.run([sys.argv[2], "run", "-test", "-c", str(outgoing)],
                                        cwd=root, text=True, capture_output=True, timeout=5)
                assert parsed.returncode == 0, (name, "Xray rejected generated fixture")
        else:
            assert outgoing.read_text() == original, name
            assert not result.stdout, name
        print('PASS', name)
        return config if valid else None


def main():
    case('one external SOCKS outbound with TCP DNS, private atomic output', VALID, valid=True)
    case('unknown top-level DNS config rejected', {**VALID, 'dns': {} })
    case('direct outbound rejected', changed('outbound', 'protocol', value='freedom'))
    case('extra outbound field rejected', changed('outbound', 'streamSettings', value={}))
    case('untrusted extra settings rejected', changed('outbound', 'settings', 'servers', value=[]))
    case('different endpoint rejected', changed('outbound', 'settings', 'address', value='1.0.0.1'))
    case('hostname cannot bootstrap outside pinned endpoint', changed('outbound', 'settings', 'address', value='proxy.example'))
    case('empty username rejected', changed('outbound', 'settings', 'user', value=''))
    case('empty password rejected', changed('outbound', 'settings', 'pass', value=''))
    case('string port rejected', changed('outbound', 'settings', 'port', value='1080'))
    case('boolean port rejected', changed('outbound', 'settings', 'port', value=True))
    case('zero port rejected', changed('outbound', 'settings', 'port', value=0))
    case('oversized port rejected', changed('outbound', 'settings', 'port', value=65536))
    case('fractional port rejected', changed('outbound', 'settings', 'port', value=1080.5))
    case('private endpoint pin rejected', VALID, endpoint='192.168.0.1')
    case('private relay pin rejected', VALID, relay='10.1.2.3')
    case('empty relay pin rejected', VALID, relay='')
    case('private expected exit rejected', VALID, expected='172.30.0.1')
    case('multiple JSON documents rejected', json.dumps(VALID) + '\n' + json.dumps(VALID), raw=True)
    case('malformed JSON rejected without content leak', '{"synthetic-password":', raw=True)
    case('shell metacharacters remain data', changed('outbound', 'settings', 'pass',
         value='synthetic-password $(touch SHOULD_NOT_EXIST) `id` \\"\n'), valid=True)


if __name__ == '__main__':
    main()
