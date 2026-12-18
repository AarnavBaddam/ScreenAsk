#!/usr/bin/env python3
"""Screenshot capture daemon. Bound to WindowServer — refuses to run without it, exits if it dies.
Auto-captures at interval when armed. Toggle via socket command."""

import atexit
import ctypes
import ctypes.util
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

# CoreGraphics — reads directly from WindowServer's display composite
_cg = ctypes.cdll.LoadLibrary('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
_cg.CGMainDisplayID.restype = ctypes.c_uint32
_cg.CGDisplayCreateImage.restype = ctypes.c_void_p
_cg.CGDisplayCreateImage.argtypes = [ctypes.c_uint32]
_cg.CGImageGetWidth.restype = ctypes.c_size_t
_cg.CGImageGetWidth.argtypes = [ctypes.c_void_p]
_cg.CGImageGetHeight.restype = ctypes.c_size_t
_cg.CGImageGetHeight.argtypes = [ctypes.c_void_p]
_cg.CGPreflightScreenCaptureAccess.restype = ctypes.c_bool
_cg.CGRequestScreenCaptureAccess.restype = ctypes.c_bool

# ImageIO — writes CGImage to PNG file
_imgio = ctypes.cdll.LoadLibrary('/System/Library/Frameworks/ImageIO.framework/ImageIO')
_imgio.CGImageDestinationCreateWithURL.restype = ctypes.c_void_p
_imgio.CGImageDestinationCreateWithURL.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p]
_imgio.CGImageDestinationAddImage.restype = None
_imgio.CGImageDestinationAddImage.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
_imgio.CGImageDestinationFinalize.restype = ctypes.c_bool
_imgio.CGImageDestinationFinalize.argtypes = [ctypes.c_void_p]

# CoreFoundation — for CFURL and CFString
_cf = ctypes.cdll.LoadLibrary('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
_cf.CFURLCreateWithFileSystemPath.restype = ctypes.c_void_p
_cf.CFURLCreateWithFileSystemPath.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int32, ctypes.c_bool]
_cf.CFStringCreateWithCString.restype = ctypes.c_void_p
_cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
_cf.CFRelease.restype = None
_cf.CFRelease.argtypes = [ctypes.c_void_p]

kCFStringEncodingUTF8 = 0x08000100
kCFURLPOSIXPathStyle = 0


def _cfstr(s):
    return _cf.CFStringCreateWithCString(None, s.encode('utf-8'), kCFStringEncodingUTF8)


def _capture_display_to_png(path):
    """Read WindowServer framebuffer via CGDisplayCreateImage, write PNG via ImageIO."""
    display_id = _cg.CGMainDisplayID()
    cg_image = _cg.CGDisplayCreateImage(display_id)
    if not cg_image:
        raise RuntimeError("CGDisplayCreateImage returned NULL — Screen Recording permission missing or display unavailable")

    try:
        path_cfstr = _cfstr(str(path))
        url = _cf.CFURLCreateWithFileSystemPath(None, path_cfstr, kCFURLPOSIXPathStyle, False)
        _cf.CFRelease(path_cfstr)

        png_type = _cfstr("public.png")
        dest = _imgio.CGImageDestinationCreateWithURL(url, png_type, 1, None)
        _cf.CFRelease(png_type)
        _cf.CFRelease(url)

        if not dest:
            raise RuntimeError("CGImageDestinationCreateWithURL failed")

        _imgio.CGImageDestinationAddImage(dest, cg_image, None)
        ok = _imgio.CGImageDestinationFinalize(dest)
        _cf.CFRelease(dest)

        if not ok:
            raise RuntimeError("CGImageDestinationFinalize failed")
    finally:
        _cf.CFRelease(cg_image)

BASE = Path(__file__).resolve().parent
SOCK_PATH = BASE / "capture.sock"
RUNTIME = BASE / "runtime"
PID_FILE = BASE / "daemon.pid"
STATE_FILE = RUNTIME / "state.json"
CAPTURE_INTERVAL = 30
CLEANUP_INTERVAL = 60
MAX_AGE_SECONDS = 600

armed = False
armed_lock = threading.Lock()
running = True
bound_ws_pid = None
_codex_procs_lock = threading.Lock()
_codex_procs = []  # tracked codex subprocesses for WindowServer coupling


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

    _capture_display_to_png(png_path)

    if not png_path.exists():
        raise RuntimeError("CGDisplayCreateImage produced no file")

    meta = {
        "timestamp": ts.isoformat(),
        "aac_active": detect_aac(),
        "display_id": _cg.CGMainDisplayID(),
        "windowserver_pid": ws_pid,
        "frontmost_app": get_frontmost_app(),
        "file": png_path.name,
        "size_bytes": png_path.stat().st_size,
        "source": "CGDisplayCreateImage",
    }
    meta_path.write_text(json.dumps(meta, indent=2) + "\n")
    return png_path, meta


def _kill_codex_procs():
    """Kill all tracked codex subprocesses (called when WindowServer dies)."""
    with _codex_procs_lock:
        for p in _codex_procs:
            try:
                p.kill()
            except Exception:
                pass
        _codex_procs.clear()


def send_to_chatgpt(png_path, meta):
    """Send screenshot to ChatGPT via codex exec in a background thread. Non-blocking, non-fatal."""
    def _run():
        meta_path = png_path.with_suffix('.json')
        try:
            proc = subprocess.Popen(
                ["/opt/homebrew/bin/codex", "exec", "-i", str(png_path),
                 "Analyze this screenshot. Describe what's on screen briefly."],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            with _codex_procs_lock:
                _codex_procs.append(proc)
            try:
                stdout, stderr = proc.communicate(timeout=120)
            finally:
                with _codex_procs_lock:
                    try:
                        _codex_procs.remove(proc)
                    except ValueError:
                        pass
            if proc.returncode == 0 and stdout.strip():
                # Merge analysis into existing metadata sidecar
                try:
                    existing = json.loads(meta_path.read_text())
                except Exception:
                    existing = dict(meta)
                existing["chatgpt_analysis"] = stdout.strip()
                meta_path.write_text(json.dumps(existing, indent=2) + "\n")
                print(f"daemon: chatgpt analysis saved for {png_path.name}", flush=True)
            else:
                print(f"daemon: codex returned {proc.returncode}: {stderr.strip()[:200]}", flush=True)
        except Exception as e:
            print(f"daemon: chatgpt send error: {e}", flush=True)

    threading.Thread(target=_run, daemon=True).start()


def check_parent_chain():
    """Log warning if daemon is not under launchd. Informational only."""
    try:
        pid = os.getpid()
        ppid = os.getppid()
        # launchd is PID 1
        if ppid != 1:
            print(f"daemon: WARNING — parent PID is {ppid}, expected 1 (launchd)", flush=True)
    except Exception:
        pass


def save_state():
    STATE_FILE.write_text(json.dumps({"armed": armed}) + "\n")


def cleanup_old_captures():
    now = time.time()
    for f in RUNTIME.glob("capture_*"):
        try:
            if now - f.stat().st_mtime > MAX_AGE_SECONDS:
                f.unlink()
        except Exception:
            pass


def cleanup_loop():
    global running
    while running:
        time.sleep(CLEANUP_INTERVAL)
        if not running:
            break
        try:
            cleanup_old_captures()
        except Exception as e:
            print(f"daemon: cleanup error: {e}", flush=True)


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
            png_path, meta = capture_screen()
            send_to_chatgpt(png_path, meta)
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
    check_parent_chain()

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

    # Check Screen Recording permission via CoreGraphics
    has_access = _cg.CGPreflightScreenCaptureAccess()
    if not has_access:
        _cg.CGRequestScreenCaptureAccess()
        print("daemon: Screen Recording not yet granted — requested access", flush=True)

    # Test direct framebuffer read on startup
    test_path = RUNTIME / "_startup_test.png"
    try:
        _capture_display_to_png(test_path)
        test_path.unlink(missing_ok=True)
        print("daemon: CGDisplayCreateImage OK — reading WindowServer framebuffer directly", flush=True)
    except Exception as e:
        print(f"daemon: WARNING — CGDisplayCreateImage failed: {e}. "
              "Grant Screen Recording permission, then restart.", flush=True)

    capture_thread = threading.Thread(target=auto_capture_loop, daemon=True)
    capture_thread.start()

    cleanup_thread = threading.Thread(target=cleanup_loop, daemon=True)
    cleanup_thread.start()

    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.bind(str(SOCK_PATH))
    os.chmod(str(SOCK_PATH), 0o700)
    sock.listen(5)
    sock.settimeout(1.0)

    print(f"daemon: listening (armed={armed})", flush=True)

    while running:
        if not windowserver_alive():
            print("daemon: WindowServer gone — killing codex procs and exiting", flush=True)
            _kill_codex_procs()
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
                            send_to_chatgpt(png_path, meta)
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
                        send_to_chatgpt(png_path, meta)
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
