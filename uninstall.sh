#!/usr/bin/env bash
set -euo pipefail
UID_NUM="$(id -u)"
AGENTS="$HOME/Library/LaunchAgents"

for label in com.screenask.daemon com.screenask.hotkey; do
    launchctl bootout "gui/${UID_NUM}/${label}" 2>/dev/null && echo "Stopped $label" || echo "$label not running"
    rm -f "$AGENTS/${label}.plist"
done

echo "Uninstalled."
