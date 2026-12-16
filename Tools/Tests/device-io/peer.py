"""Run an engine CLI against an ephemeral DeviceLink loopback peer."""
import hmac
import os
from pathlib import Path
import socket
import subprocess
import sys
import time


def serve(client, mode):
    client.settimeout(5)
    challenge = b"ab" * 16
    for fragment in (challenge[:9], challenge[9:], b"\n"):
        client.sendall(fragment)
        time.sleep(0.03)
    with client.makefile("rb") as reader:
        digest = hmac.digest(b"01234567", challenge + b" " + mode, "sha256")
        assert reader.readline() == mode + b" " + digest.hex().encode() + b"\n"
        if mode == b"MIC":
            client.sendall(b"BUSY\n")
            return
        client.sendall(b"OK\n")
        if mode == b"INPUT":
            assert reader.readline() == b"move 3 -5\n"
            client.sendall(b"done\0")


if __name__ == "__main__":
    tests = Path(__file__).resolve().parent
    with socket.create_server(("127.0.0.1", 0)) as server:
        server.settimeout(20)
        env = dict(os.environ, DORA_TEST_PORT=str(server.getsockname()[1]),
                   DORA_TEST_ROOT=str(tests.parents[2]),
                   DORA_CLI_SCRIPT=str(tests / "transport.lua"))
        with subprocess.Popen(sys.argv[1:] + ["cli"], env=env) as engine:
            try:
                for mode in (b"PAIR", b"INPUT", b"MIC"):
                    client, _ = server.accept()
                    with client:
                        serve(client, mode)
                assert engine.wait(timeout=10) == 0
            finally:
                if engine.poll() is None:
                    engine.kill()
