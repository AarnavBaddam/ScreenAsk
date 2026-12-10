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

# 2. capsask.py blinks the LED by writing to the keyboard's /dev/input/eventN, which needs the input group.
#    (Note: the input group can also read every keystroke. That is the cost of blinking without root.)
user="${SUDO_USER:-}"
if [ -n "$user" ] && ! id -nG "$user" | grep -qw input; then
    usermod -aG input "$user"
    echo "added $user to the input group: log out and back in before the LED can blink."
fi

echo "caps setup done. Test: tap Caps (should NOT toggle) -> screenshot+AI -> LED blinks the letter."
echo "Shift+Caps still toggles Caps Lock normally."

# --- undo (run as root to revert) ---
# systemctl disable --now keyd; pacman -Rns keyd
# rm /etc/keyd/default.conf; gpasswd -d "$SUDO_USER" input
# older setups also wrote /etc/udev/rules.d/99-screenask-capsled.rules: rm it, then udevadm control --reload
