#!/bin/bash
# Installs ScreenAsk for Hyprland on Arch Linux, then starts it. Run it again to update.
set -euo pipefail
cd "$(dirname "$0")"

pkgs=(python python-gobject python-pillow grim)
command -v qs >/dev/null || pkgs+=(quickshell)  # Serpantinum already brings Quickshell, maybe as quickshell-git
sudo pacman -S --needed "${pkgs[@]}"

DEST="${XDG_CONFIG_HOME:-$HOME/.config}/quickshell/screenask"
mkdir -p "$DEST"
cp shell.qml Card.qml Toast.qml AskPanel.qml SettingsPanel.qml SetupPanel.qml screenask.py icon.svg "$DEST/"
python3 "$DEST/screenask.py" --selftest

# Opening ScreenAsk from the app launcher shows Setup, or starts it if it isn't running.
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$APPS"
cat > "$APPS/screenask.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=ScreenAsk
Comment=Ask ChatGPT about your screen
Icon=$DEST/icon.svg
Exec=sh -c "qs -c screenask ipc call screenask setup || exec qs -c screenask"
Terminal=false
Categories=Utility;
EOF

# Restart a running copy so it picks up the new files.
if qs -c screenask ipc call screenask quit >/dev/null 2>&1; then sleep 1; fi
setsid -f qs -c screenask >/dev/null 2>&1
echo "ScreenAsk is running. Setup shows the lines to add to your Hyprland config for the hotkeys."
