#!/usr/bin/env python3
"""Double-tap Alt: screenshot the focused monitor, ask an AI, flash the answer for one second.

Hyprland runs this on every Alt tap. Only a second tap within 1 s asks. Tries Claude, then Codex, then
Gemini (agy), and shows the first answer. An answer ending in ? is a guess. Reuses screenask.py for the screenshot and the Codex call.
"""
import base64
import fcntl
import json
import os
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
FLASH = HERE / "flash.qml"  # tiny black badge overlay, our own notification
STAMP = Path(os.environ.get("XDG_RUNTIME_DIR") or Path.home() / ".cache") / "screenask-alt-tap"
LOG = STAMP.with_name("screenask-quick.log")
WINDOW = 1.0  # seconds between the two taps
COOLDOWN = 600  # seconds to skip an AI after it fails (out of usage, signed out)
TIMEOUT = 45  # seconds each AI gets before the next one is tried
AGY_MODEL = "gemini-4-hydrogen-low"  # fastest; `agy models` lists the others
QUESTION = ("Answer the question on my screen. Reply with only the final answer in its simplest form: "
            "a word, number, letter or short phrase. No explanation, no Markdown. "
            "If it is multiple choice, reply with only the letter of the correct option. When the options "
            "have no letters, call them A, B, C and so on from top to bottom. "
            "Never explain or ask for another screenshot: if part of it is cut off or unclear, give your best "
            "guess in the same short form. If you are not sure of the answer, put ? right after it, for example B? "
            "If there is nothing to answer at all, reply with only ?")


def log(text, source="-"):
    try:  # last answers, for debugging; a log problem must never stop the answer
        if LOG.exists() and LOG.stat().st_size > 256_000:
            LOG.unlink()
        with open(LOG, "a") as f:
            f.write(f"{time.strftime('%H:%M:%S')} {source} {text!r}\n")
    except OSError:
        pass


def notify(text, ms, source="-"):
    log(text, source)
    if flash(text, ms):
        return  # shown as our own black badge
    try:  # fallback -e: transient, so it pops and goes without piling up in the notification center
        subprocess.run(["notify-send", "-e", "-a", "ScreenAsk", "-t", str(ms), text], check=False, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        pass  # no notification daemon: nothing else can show it


def flash(text, ms):
    """Show the answer as a tiny black badge, top-right, via our own one-shot Quickshell overlay (flash.qml).
    Detached: it quits itself after ms. Returns False if Quickshell can't be launched, so notify-send still runs."""
    try:
        subprocess.Popen(["quickshell", "-p", str(FLASH)], start_new_session=True,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         env={**os.environ, "SCREENASK_FLASH": text, "SCREENASK_MS": str(ms)})
        return True
    except OSError:
        return False


def cli(s, args, folder, env=None, stdin=None):
    # Own process group: on timeout the CLI and every child it started die, so none holds the pipes open.
    p = subprocess.Popen(args, cwd=folder, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True, start_new_session=True)
    try:
        out, err = p.communicate(stdin, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        s.kill_group(p)
        p.wait()
        raise RuntimeError(f"no answer within {TIMEOUT} s") from None
    out = (out or "").strip()
    if p.returncode != 0 or not out:
        lines = (err or out or "").strip().splitlines()
        raise RuntimeError(lines[-1] if lines else f"{args[0]} exited with status {p.returncode}")
    return out


def ask_codex(s, shot):
    # ChatGPT sign-in; keep=False leaves no session on disk
    return "".join(v for kind, v in s.codex_ask(QUESTION, shot.read_bytes(), None, False, TIMEOUT) if kind == "text")


def claude_result(out):
    """The answer from `claude -p --output-format stream-json`: the text of its final "result" line."""
    for line in reversed(out.splitlines()):
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if isinstance(obj, dict) and obj.get("type") == "result":
            if obj.get("is_error") or not isinstance(obj.get("result"), str):
                raise RuntimeError(str(obj.get("result") or obj.get("subtype") or "Claude failed"))
            return obj["result"]
    raise RuntimeError("no result from Claude")


def ask_claude(s, shot):
    # Claude sign-in. The screenshot goes in the message itself, so Claude gets no tools at all: text on screen
    # can't make it read your files. Project-only settings skip your hooks and plugins so it starts fast.
    env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE_CODE") and k != "CLAUDECODE"}
    message = {"type": "user", "message": {"role": "user", "content": [
        {"type": "image", "source": {"type": "base64", "media_type": "image/jpeg",
                                     "data": base64.b64encode(shot.read_bytes()).decode()}},
        {"type": "text", "text": QUESTION}]}}
    out = cli(s, ["claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                  "--model", "sonnet", "--tools", "", "--no-session-persistence", "--setting-sources", "project",
                  "--strict-mcp-config", "--disable-slash-commands"], shot.parent, env, json.dumps(message) + "\n")
    return claude_result(out)


def ask_agy(s, shot):
    # Antigravity CLI: Google sign-in (Gemini plan). Absolute path: a bare file name got "Use an absolute path." back.
    # Risk: agy reads any file and fetches any URL even with --sandbox and deny rules, so text on screen could make it
    # send your files away. Kept last, for when Claude and Codex both fail.
    return cli(s, ["agy", "-p", f"{QUESTION} @{shot}", "--model", AGY_MODEL, "--sandbox",
                   "--disable-slash-commands"], shot.parent)


AIS = [("Claude", ask_claude), ("Codex", ask_codex), ("Gemini", ask_agy)]


def cooling(skip):
    try:
        return time.time() - skip.stat().st_mtime < COOLDOWN
    except OSError:
        return False


def main():
    # Hyprland's PATH lacks ~/.local/bin, where claude, codex and agy live
    os.environ["PATH"] = f"{Path.home() / '.local/bin'}:{os.environ.get('PATH', '')}"
    now = time.time()
    try:
        last = float(STAMP.read_text())
    except (OSError, ValueError):
        last = 0.0
    if now - last > WINDOW:
        STAMP.write_text(str(now))
        return
    STAMP.unlink(missing_ok=True)  # a third tap starts a new pair

    import screenask as s  # heavy imports only once we know we're asking
    folder = s.RUNTIME / "quick"
    shot = folder / f"{os.getpid()}.jpg"
    try:
        s.private_dir(folder)
        lock = open(folder / "lock", "w")
        try:  # one ask at a time: a second double-tap mid-answer would race it
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            notify("Still answering…", 800, "busy")
            return
        shot.write_bytes(s.Screen().capture().jpeg)
        # Skip AIs that failed recently, unless all did: a network blip shouldn't lock you out for 10 minutes.
        ais = [a for a in AIS if not cooling(folder / f"skip-{a[0]}")] or AIS
        errors = []
        for name, ask in ais:
            skip = folder / f"skip-{name}"
            try:
                answer = s.sanitize(" ".join(l for l in ask(s, shot).splitlines() if l.strip())).strip("*`# ")
            except Exception as e:  # out of usage, not signed in, not installed, timed out: try the next one
                errors.append(f"{name}: {e}")
                skip.touch()  # don't spend seconds on it again for a while
                continue
            skip.unlink(missing_ok=True)
            if answer:
                notify(answer, 1000, name)
                return
            errors.append(f"{name}: empty answer")
        # A tiny "!" badge, not the error text: a long sentence on screen draws attention. Details go to the log.
        log(" | ".join(errors), "error")
        notify("!", 1000, "error")
    except Exception as e:  # any failure should still say something, not vanish
        log(repr(e), "error")
        notify("!", 1000, "error")
    finally:
        shot.unlink(missing_ok=True)


def selftest():
    ok = '{"type":"system","subtype":"init"}\n{"type":"result","subtype":"success","is_error":false,"result":"B"}'
    assert claude_result(ok) == "B"
    for bad in ['{"type":"result","is_error":true,"result":"Not logged in"}', "", "noise"]:
        try:
            claude_result(bad)
            raise AssertionError(f"accepted {bad!r}")
        except RuntimeError:
            pass
    print("selftest ok")


if __name__ == "__main__":
    selftest() if "--selftest" in sys.argv else main()
