#!/usr/bin/env python3
"""Single Caps Lock press (keyd remaps Caps -> F13; Hyprland runs this on F13): screenshot the focused monitor,
ask an AI for ONE option letter, then blink the Caps Lock LED that many times (A=1, B=2, ... Z=26). No notification,
no question mark, no multiple answers -- this method is deliberately one letter only. Shift+Caps keeps the real
Caps Lock (keyd handles that). Reuses quickask.py's AI callers with a stricter one-letter prompt.
"""
import fcntl
import glob
import os
import re
import struct
import sys
import time
from pathlib import Path

# One letter only. No "?", no multiple options: this method encodes a single A-Z as blinks, so it must commit.
CAPS_QUESTION = (
    "Answer the multiple-choice question on my screen. Reply with ONLY one capital letter: the single best option. "
    "If the options are not lettered, label them A, B, C and so on from the top down and give that letter. "
    "Always choose exactly one, your best guess even if unsure. Never reply with more than one letter, a word, "
    "punctuation, or any explanation. Output only that one letter.")

# Driving the physical Caps Lock LED through /sys/class/leds is fought by the kernel re-syncing it to the real
# caps state (and keyd grabs the keyboards). Writing an EV_LED event to the keyboard's /dev/input/eventN works.
EV_LED, LED_CAPSL = 0x11, 0x01
ON = 0.25          # LED on, seconds
OFF = 0.30         # LED off between blinks within a letter -- spaced enough to count, not dragging
LEAD = 0.6         # pause before the blinks, so the first is clearly a start, not the key press


def led_devices():
    """Every keyboard event device that has a Caps Lock LED (found via sysfs, so event numbers aren't hardcoded)."""
    devs = []
    for led in glob.glob("/sys/class/leds/*capslock*"):
        inp = os.path.basename(led).split("::")[0]  # e.g. input3::capslock -> input3
        for ev in glob.glob(f"/sys/class/input/{inp}/event*"):
            devs.append("/dev/input/" + os.path.basename(ev))
    return devs


DEVS = led_devices()


def set_led(on):
    """Set the Caps Lock LED on every keyboard. Returns True if at least one write succeeded."""
    ok = False
    for dev in DEVS:
        try:
            with open(dev, "wb", buffering=0) as f:
                f.write(struct.pack("=qqHHi", 0, 0, EV_LED, LED_CAPSL, 1 if on else 0))
                f.write(struct.pack("=qqHHi", 0, 0, 0, 0, 0))  # SYN_REPORT
            ok = True
        except OSError:
            pass
    return ok


def caps_state():
    for f in glob.glob("/sys/class/leds/*capslock*/brightness"):
        try:
            return 1 if int((open(f).read() or "0").strip() or "0") else 0
        except (OSError, ValueError):
            pass
    return 0


def blink(n):
    """Blink the caps LED n times, then restore the real caps state. False if no LED is writable."""
    prev = caps_state()
    if not set_led(False):
        return False
    time.sleep(LEAD)
    for _ in range(n):
        set_led(True)
        time.sleep(ON)
        set_led(False)
        time.sleep(OFF)
    if prev:
        set_led(True)  # leave it as the real caps lock state found it
    return True


def letter_to_n(answer):
    """A=1 ... Z=26. Always guesses when there is any letter: a lone letter ("B", "(B)") wins, then the last
    standalone capital in a wordy reply ("The answer is B." -> B), then the first letter at all. 0 = no letter."""
    core = "".join(ch for ch in answer if ch.isascii() and ch.isalnum())
    if len(core) == 1 and core.isalpha():
        pick = core
    else:
        caps = re.findall(r"\b[A-Z]\b", answer)
        pick = caps[-1] if caps else next((c for c in core if c.isalpha()), "")
    return ord(pick.upper()) - 64 if pick else 0


def main():
    # Hyprland's PATH lacks ~/.local/bin, where claude, codex and agy live.
    os.environ["PATH"] = f"{Path.home() / '.local/bin'}:{os.environ.get('PATH', '')}"
    import screenask as s   # reuse the screenshot, sanitiser and Codex call
    import quickask as q    # reuse the AI callers and cooldown logic

    folder = s.RUNTIME / "caps"
    s.private_dir(folder)
    lock = open(folder / "lock", "w")
    try:  # one at a time: a second press mid-answer is ignored, not queued
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return

    q.QUESTION = CAPS_QUESTION  # same AI callers, stricter one-letter prompt
    shot = folder / f"{os.getpid()}.jpg"
    try:
        shot.write_bytes(s.Screen().capture().jpeg)
        ais = [a for a in q.AIS if not q.cooling(folder / f"skip-{a[0]}")] or q.AIS
        for name, ask in ais:
            skip = folder / f"skip-{name}"
            try:
                answer = s.sanitize(" ".join(ask(s, shot).split())).strip("*`#?. ")
            except Exception:  # out of usage, signed out, timed out: try the next AI
                skip.touch()
                continue
            skip.unlink(missing_ok=True)
            # A reply came back: this is the final answer. Never fall through to the next AI, so the
            # unsandboxable agy stays a true last resort -- only when Claude and Codex both fail, not when
            # one of them answers without a letter. See [[no-agy-screen-input]].
            q.log(answer, f"caps-{name}")
            n = letter_to_n(answer)
            if n:
                blink(n)  # the LED is the only output: never a notification, even when it can't blink
            return
        q.log("all AIs failed", "caps-error")  # silent on purpose: no blink means no answer
    except Exception as e:  # no screenshot or anything else: stay silent, but leave a trace in the log
        q.log(repr(e), "caps-error")
    finally:
        shot.unlink(missing_ok=True)


def selftest():
    assert letter_to_n("A") == 1 and letter_to_n("c") == 3 and letter_to_n("Z") == 26
    assert letter_to_n("B.") == 2 and letter_to_n("(D)") == 4 and letter_to_n(" b ") == 2
    assert letter_to_n("The answer is B.") == 2 and letter_to_n("I think C") == 3  # wordy: still guesses
    assert letter_to_n("sorry") == 19  # no standalone capital: first letter, a guess beats nothing
    assert letter_to_n("123") == 0 and letter_to_n("") == 0 and letter_to_n("É") == 0 and letter_to_n("?") == 0
    print("selftest ok")


if __name__ == "__main__":
    selftest() if "--selftest" in sys.argv else main()
