#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
AGENTS="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

mkdir -p "$DIR/runtime"
mkdir -p "$AGENTS"

# Compile hotkey monitor
echo "Compiling hotkey.swift..."
swiftc -O -o "$DIR/hotkey" "$DIR/hotkey.swift"
chmod +x "$DIR/hotkey"
echo "Built $DIR/hotkey"

# Daemon LaunchAgent
cat > "$AGENTS/com.screenask.daemon.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.screenask.daemon</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/python3</string>
        <string>${DIR}/daemon.py</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>AssociatedBundleIdentifiers</key>
    <array>
        <string>com.screenask.hotkey</string>
    </array>
    <key>StandardOutPath</key>
    <string>${DIR}/runtime/daemon.log</string>
    <key>StandardErrorPath</key>
    <string>${DIR}/runtime/daemon.log</string>
</dict>
</plist>
EOF

# Hotkey LaunchAgent
cat > "$AGENTS/com.screenask.hotkey.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.screenask.hotkey</string>
    <key>ProgramArguments</key>
    <array>
        <string>${DIR}/hotkey</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>${DIR}/runtime/hotkey.log</string>
    <key>StandardErrorPath</key>
    <string>${DIR}/runtime/hotkey.log</string>
</dict>
</plist>
EOF

# Unload old, load new
for label in com.screenask.daemon com.screenask.hotkey; do
    launchctl bootout "gui/${UID_NUM}/${label}" 2>/dev/null || true
done

launchctl bootstrap "gui/${UID_NUM}" "$AGENTS/com.screenask.daemon.plist"
launchctl bootstrap "gui/${UID_NUM}" "$AGENTS/com.screenask.hotkey.plist"

echo ""
echo "Installed and running."
echo ""
echo "Required permissions (System Settings > Privacy & Security):"
echo "  Screen Recording  →  Hotkey.app (at $DIR/Hotkey.app)"
echo "  Accessibility     →  Hotkey.app (at $DIR/Hotkey.app)"
echo ""
echo "Press right Command alone to toggle capture on/off."
echo "Caps Lock will flash once on toggle."
