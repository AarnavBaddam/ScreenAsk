#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"

# Try graceful quit via socket first
if [ -S "$DIR/capture.sock" ]; then
    python3 "$DIR/client.py" quit 2>/dev/null && exit 0
fi

# Fallback: kill by pidfile
PIDFILE="$DIR/daemon.pid"
if [ -f "$PIDFILE" ]; then
    PID="$(cat "$PIDFILE")"
    kill "$PID" 2>/dev/null && echo "sent SIGTERM to $PID" || echo "process $PID not running"
    rm -f "$PIDFILE"
else
    echo "no pidfile found"
fi
