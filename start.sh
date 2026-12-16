#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
PIDFILE="$DIR/daemon.pid"

if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    echo "daemon already running (pid $(cat "$PIDFILE"))"
    exit 0
fi

nohup python3 "$DIR/daemon.py" >> "$DIR/runtime/daemon.log" 2>&1 &
echo "daemon started (pid $!)"
