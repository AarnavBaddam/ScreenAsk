#!/bin/bash
# One-time root setup for the Caps Lock answer-blink method. Run with: sudo bash setup-caps.sh
# Reversible: see the "undo" lines at the bottom (commented).
set -euo pipefail
[ "$EUID" -eq 0 ] || { echo "run as root: sudo bash $0"; exit 1; }

# 1. keyd: remap Caps -> F13 (plain), Shift+Caps -> real Caps Lock. keyd passes every other key through untouched.
pacman -S --needed --noconfirm keyd
install -d /etc/keyd
cat > /etc/keyd/default.conf <<'EOF'
[ids]
*

[main]
# plain Caps becomes F13 (Hyprland binds F13 to capsask.py); it no longer toggles Caps Lock
capslock = f13

[shift]
# Shift+Caps keeps the real Caps Lock toggle
capslock = capslock
EOF
systemctl enable --now keyd
keyd reload 2>/dev/null || true

# 2. Let this user write the Caps Lock LED (needed to blink it). 0666 on the brightness attribute only.
cat > /etc/udev/rules.d/99-screenask-capsled.rules <<'EOF'
ACTION=="add", SUBSYSTEM=="leds", KERNEL=="*capslock*", RUN+="/bin/chmod 0666 /sys/class/leds/%k/brightness"
EOF
udevadm control --reload
chmod 0666 /sys/class/leds/*capslock*/brightness 2>/dev/null || true

echo "caps setup done. Test: tap Caps (should NOT toggle) -> screenshot+AI -> LED blinks the letter."
echo "Shift+Caps still toggles Caps Lock normally."

# --- undo (run as root to revert) ---
# systemctl disable --now keyd; pacman -Rns keyd
# rm /etc/keyd/default.conf /etc/udev/rules.d/99-screenask-capsled.rules; udevadm control --reload
