#!/usr/bin/env python3
"""Client for screenask daemon. Sends a command over capture.sock."""

import json
import socket
import sys
from pathlib import Path

SOCK_PATH = Path(__file__).resolve().parent / "capture.sock"
COMMANDS = ("capture", "toggle", "status", "quit")


def send(cmd="capture"):
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(30)
    sock.connect(str(SOCK_PATH))
    sock.sendall(cmd.encode())
    sock.shutdown(socket.SHUT_WR)
    chunks = []
    while True:
        chunk = sock.recv(65536)
        if not chunk:
            break
        chunks.append(chunk)
    sock.close()
    return json.loads(b"".join(chunks).decode())


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "capture"
    if cmd not in COMMANDS:
        print(f"usage: {sys.argv[0]} [{' | '.join(COMMANDS)}]", file=sys.stderr)
        sys.exit(1)
    resp = send(cmd)
    print(json.dumps(resp, indent=2))
    sys.exit(0 if resp.get("ok") else 1)
