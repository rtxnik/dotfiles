"""Run Xray with synthetic loopback ingress and a fake SOCKS5/DNS upstream."""
import json
import os
from pathlib import Path
import queue
import socket
from socketserver import BaseRequestHandler, ThreadingTCPServer
import struct
import subprocess
import sys
import tempfile
import threading
import time

from test_residential_profile import VALID, case

NAME = b"\x08isolated\x07invalid\x00"
MISSING = b"\x07missing\x07invalid\x00"
ANSWERS = {
    1: socket.inet_aton("192.0.2.53"),
    16: b"\x0bthrough-tcp",
    28: socket.inet_pton(socket.AF_INET6, "2001:db8::53"),
    33: struct.pack("!HHH", 10, 20, 443) + NAME,
    65: b"\x00\x01\x00",
}


def read_exact(stream, count):
    data = stream.read(count)
    assert len(data) == count, (count, len(data))
    return data


def dns_reply(message):
    assert len(message) >= 17
    end = message.index(b"\x00", 12) + 5
    kind, query_class = struct.unpack("!HH", message[end - 4:end])
    assert query_class == 1 and kind in ANSWERS, kind
    if message[12:end - 4] == MISSING:
        return -kind, message[:2] + struct.pack("!HHHHH", 0x8183, 1, 0, 0, 0) + message[12:end]
    payload = ANSWERS[kind]
    header = message[:2] + struct.pack("!HHHHH", 0x8180, 1, 1, 0, 0)
    answer = b"\xc0\x0c" + struct.pack("!HHIH", kind, 1, 60, len(payload)) + payload
    return kind, header + message[12:end] + answer


class FakeSOCKS(BaseRequestHandler):
    def handle(self):
        self.request.settimeout(5)
        try:
            with self.request.makefile("rb") as stream:
                version, count = read_exact(stream, 2)
                assert version == 5 and 2 in read_exact(stream, count)
                self.request.sendall(b"\x05\x02")
                version, count = read_exact(stream, 2)
                assert version == 1
                assert read_exact(stream, count) == b"synthetic-user"
                assert read_exact(stream, read_exact(stream, 1)[0]) == b"synthetic-password"
                self.request.sendall(b"\x01\x00")
                assert read_exact(stream, 10) == b"\x05\x01\x00\x01\x01\x01\x01\x01\x00\x35"
                self.request.sendall(b"\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
                while size := stream.read(2):
                    request = read_exact(stream, struct.unpack("!H", size)[0])
                    kind, reply = dns_reply(request)
                    self.server.events.put(kind)
                    self.request.sendall(struct.pack("!H", len(reply)) + reply)
        except (AssertionError, OSError, ValueError, struct.error) as error:
            self.server.events.put(error)


class SOCKSServer(ThreadingTCPServer):
    daemon_threads = True


def client_query(port, socktype, kind, serial, name=NAME):
    query = struct.pack("!HHHHHH", serial, 0x0100, 1, 0, 0, 0) + name + struct.pack("!HH", kind, 1)
    with socket.socket(socket.AF_INET, socktype) as client:
        client.settimeout(5)
        client.connect(("127.0.0.1", port))
        if socktype == socket.SOCK_STREAM:
            client.sendall(struct.pack("!H", len(query)) + query)
            with client.makefile("rb") as stream:
                reply = read_exact(stream, struct.unpack("!H", read_exact(stream, 2))[0])
        else:
            client.sendall(query)
            reply = client.recv(2048)
    reply_id, flags, _, answer_count = struct.unpack("!HHHH", reply[:8])
    if name == MISSING:
        assert reply_id == serial and flags & 0xF == 3 and answer_count == 0, reply.hex()
        return
    assert reply_id == serial and flags & 0xF == 0 and answer_count >= 1, (kind, reply.hex())
    assert ANSWERS[kind] in reply, (kind, reply.hex())


def main(binary):
    config = case("canonical residential DNS configuration", VALID, valid=True)
    with tempfile.TemporaryDirectory(prefix="ws-xray-loopback-") as directory, SOCKSServer(
            ("127.0.0.1", 0), FakeSOCKS) as upstream:
        upstream.events = queue.Queue()
        thread = threading.Thread(target=upstream.serve_forever, daemon=True)
        thread.start()
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]
        config["outbounds"][0]["settings"]["address"] = "127.0.0.1"
        config["outbounds"][0]["settings"]["port"] = upstream.server_address[1]
        # Bypass only the kernel's transparent listen path. Xray still uses
        # the exact DNS routing, forwarder and SOCKS client from the recipe.
        config["inbounds"] = [{
            "tag": "transparent", "listen": "127.0.0.1", "port": port,
            "protocol": "dokodemo-door",
            "settings": {"network": "tcp,udp", "address": "1.1.1.1", "port": 53},
        }]
        root = Path(directory)
        source = root / "fixture.json"
        source.write_text(json.dumps(config))
        logfile = root / "xray.log"
        try:
            with logfile.open("wb") as log, subprocess.Popen(
                    [str(binary), "run", "-c", str(source)], cwd=root,
                    stdout=log, stderr=log, env={"PATH": os.defpath}) as xray:
                try:
                    limit = time.monotonic() + 5
                    while b"started" not in logfile.read_bytes() and time.monotonic() < limit:
                        assert xray.poll() is None, "Xray exited before DNS tests"
                        time.sleep(0.02)
                    assert b"started" in logfile.read_bytes(), "Xray startup timed out"
                    serial = 0
                    for socktype in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
                        for kind in ANSWERS:
                            serial += 1
                            client_query(port, socktype, kind, serial)
                        serial += 1
                        client_query(port, socktype, 33, serial, MISSING)
                finally:
                    xray.terminate()
                    try:
                        xray.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        xray.kill()
                        xray.wait(timeout=3)
            events = list(upstream.events.queue)
            assert all(isinstance(event, int) for event in events), events
            assert set(events) == ANSWERS.keys() | {-33}, events
            # A/AAAA may be served from Xray's cache on the second transport.
            for kind in (16, 33, 65, -33):
                assert events.count(kind) == 2, events
        finally:
            upstream.shutdown()
            thread.join(timeout=3)
    print("PASS: A, AAAA, TXT, SRV and HTTPS over TCP SOCKS for TCP/UDP clients")


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
