#!/usr/bin/env python3
"""Screenshot capture daemon. Bound to WindowServer — refuses to run without it, exits if it dies.
Auto-captures at interval when armed. Toggle via socket command."""

import atexit
import json
import os
import signal
import socket
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

BASE = Path(__file__).resolve().parent
SOCK_PATH = BASE / "capture.sock"
RUNTIME = BASE / "runtime"
PID_FILE = BASE / "daemon.pid"
STATE_FILE = RUNTIME / "state.json"
CAPTURE_INTERVAL = 30

armed = False
armed_lock = threading.Lock()
running = True
bound_ws_pid = None


def get_windowserver_pid():
    try:
        r = subprocess.run(["pgrep", "-x", "WindowServer"],
                           capture_output=True, text=True, timeout=5)
        return int(r.stdout.strip()) if r.returncode == 0 else None
    except Exception:
        return None


def require_windowserver():
    pid = get_windowserver_pid()
    if pid is None:
        raise RuntimeError("WindowServer not running")
    return pid


def windowserver_alive():
    pid = get_windowserver_pid()
    if pid is None:
        return False
    if bound_ws_pid is not None and pid != bound_ws_pid:
        return False
    return True


def detect_aac():
    try:
        r = subprocess.run(["pgrep", "-x", "AssistiveAccessHost"],
                           capture_output=True, timeout=5)
        return r.returncode == 0
    except Exception:
        return False


def get_frontmost_app():
    try:
        r = subprocess.run(
            ["osascript", "-e",
             'tell application "System Events" to get name of first application process whose frontmost is true'],
            capture_output=True, text=True, timeout=5)
        return r.stdout.strip() if r.returncode == 0 else None
    except Exception:
        return None


def capture_screen():
    ws_pid = require_windowserver()

    ts = datetime.now(timezone.utc)
    stamp = ts.strftime("%Y%m%d_%H%M%S_%f")
    png_path = RUNTIME / f"capture_{stamp}.png"
    meta_path = RUNTIME / f"capture_{stamp}.json"

    r = subprocess.run(["screencapture", "-x", "-C", "-t", "png", str(png_path)],
                       capture_output=True, timeout=15)
    if r.returncode != 0 or not png_path.exists():
        raise RuntimeError(f"screencapture failed: {r.stderr.decode(errors='replace')}")

    meta = {
        "timestamp": ts.isoformat(),
        "aac_active": detect_aac(),
        "display_id": 0,
        "windowserver_pid": ws_pid,
        "frontmost_app": get_frontmost_app(),
        "file": png_path.name,
        "size_bytes": png_path.stat().st_size,
    }
    meta_path.write_text(json.dumps(meta, indent=2) + "\n")
    return png_path, meta


def save_state():
    STATE_FILE.write_text(json.dumps({"armed": armed}) + "\n")


def auto_capture_loop():
    global running
    while running:
        time.sleep(CAPTURE_INTERVAL)
        if not running:
            break
        with armed_lock:
            if not armed:
                continue
        if not windowserver_alive():
            continue
        try:
            capture_screen()
        except Exception as e:
            print(f"daemon: auto-capture error: {e}", flush=True)


def cleanup():
    try:
        SOCK_PATH.unlink(missing_ok=True)
    except Exception:
        pass
    try:
        PID_FILE.unlink(missing_ok=True)
    except Exception:
        pass


def handle_signal(signum, frame):
    global running
    running = False
    cleanup()
    sys.exit(0)


def serve():
    global armed, running, bound_ws_pid
    RUNTIME.mkdir(exist_ok=True)

    bound_ws_pid = require_windowserver()
    print(f"daemon: bound to WindowServer PID {bound_ws_pid}", flush=True)

    if SOCK_PATH.exists():
        SOCK_PATH.unlink()

    PID_FILE.write_text(str(os.getpid()) + "\n")
    atexit.register(cleanup)
    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    if STATE_FILE.exists():
        try:
            armed = json.loads(STATE_FILE.read_text()).get("armed", False)
        except Exception:
            armed = False
    save_state()

    # Request Screen Recording access — registers with TCC so it appears in System Settings
    try:
        import ctypes
        cg = ctypes.cdll.LoadLibrary('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
        cg.CGPreflightScreenCaptureAccess.restype = ctypes.c_bool
        cg.CGRequestScreenCaptureAccess.restype = ctypes.c_bool
        has_access = cg.CGPreflightScreenCaptureAccess()
        if not has_access:
            cg.CGRequestScreenCaptureAccess()
            print("daemon: Screen Recording not yet granted — requested access", flush=True)
    except Exception as e:
        print(f"daemon: TCC preflight error: {e}", flush=True)

    # Test screencapture on startup — detect missing Screen Recording permission early
    test_path = RUNTIME / "_startup_test.png"
    try:
        tr = subprocess.run(["screencapture", "-x", "-C", "-t", "png", str(test_path)],
                            capture_output=True, timeout=10)
        if tr.returncode != 0 or not test_path.exists():
            print("daemon: WARNING — screencapture failed at startup. "
                  "Grant Screen Recording to Hotkey.app in "
                  "System Settings > Privacy & Security > Screen Recording, "
                  "then restart this daemon.", flush=True)
        else:
            test_path.unlink(missing_ok=True)
            print("daemon: screencapture OK", flush=True)
    except Exception as e:
        print(f"daemon: WARNING — screencapture test error: {e}", flush=True)

    capture_thread = threading.Thread(target=auto_capture_loop, daemon=True)
    capture_thread.start()

    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.bind(str(SOCK_PATH))
    os.chmod(str(SOCK_PATH), 0o700)
    sock.listen(5)
    sock.settimeout(1.0)

    print(f"daemon: listening (armed={armed})", flush=True)

    while running:
        if not windowserver_alive():
            print("daemon: WindowServer gone — exiting", flush=True)
            break

        try:
            conn, _ = sock.accept()
        except socket.timeout:
            continue
        except OSError:
            break

        try:
            data = conn.recv(4096).decode(errors="replace").strip()

            if data == "capture":
                with armed_lock:
                    if not armed:
                        resp = json.dumps({"ok": False, "error": "not armed"})
                    else:
                        try:
                            png_path, meta = capture_screen()
                            resp = json.dumps({"ok": True, "file": str(png_path), "meta": meta})
                        except Exception as e:
                            resp = json.dumps({"ok": False, "error": str(e)})

            elif data == "toggle":
                with armed_lock:
                    armed = not armed
                    save_state()
                    now_armed = armed
                print(f"daemon: armed={now_armed}", flush=True)
                if now_armed:
                    # Immediate capture on arm
                    try:
                        png_path, meta = capture_screen()
                        resp = json.dumps({"ok": True, "armed": True, "file": str(png_path), "meta": meta})
                    except Exception as e:
                        resp = json.dumps({"ok": True, "armed": True, "capture_error": str(e)})
                else:
                    resp = json.dumps({"ok": True, "armed": False})

            elif data == "status":
                resp = json.dumps({
                    "ok": True,
                    "pid": os.getpid(),
                    "armed": armed,
                    "aac_active": detect_aac(),
                    "windowserver_pid": get_windowserver_pid(),
                    "bound_ws_pid": bound_ws_pid,
                })

            elif data == "quit":
                conn.sendall(json.dumps({"ok": True, "msg": "shutting down"}).encode())
                conn.close()
                break
            else:
                resp = json.dumps({"ok": False, "error": f"unknown command: {data}"})

            conn.sendall(resp.encode())
        except Exception as e:
            try:
                conn.sendall(json.dumps({"ok": False, "error": str(e)}).encode())
            except Exception:
                pass
        finally:
            try:
                conn.close()
            except Exception:
                pass

    running = False
    sock.close()
    cleanup()
    print("daemon: stopped", flush=True)


if __name__ == "__main__":
    serve()
