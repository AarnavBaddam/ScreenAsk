/// Right-Command hotkey monitor for screenask.
/// Tap right command alone → flash caps lock once → send "toggle" to daemon socket.
/// Requires Accessibility permission.

import Foundation
import CoreGraphics
import ApplicationServices
import IOKit
import IOKit.hid

// MARK: - Config

let sockPath: String = {
    let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
    return "\(home)/.screenask/capture.sock"
}()

let kVK_RightCommand: Int64 = 0x36
let kVK_LeftCommand: Int64 = 0x37
let capsLockVK: UInt16 = 0x39

// MARK: - State

var rightCmdPending = false
var globalTap: CFMachPort?

// MARK: - Caps Lock Flash

func flashCapsLock() {
    let matching = IOServiceMatching("IOHIDSystem") as CFDictionary
    let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
    guard service != IO_OBJECT_NULL else {
        fputs("hotkey: IOHIDSystem not found\n", stderr)
        return
    }

    var connect: io_connect_t = IO_OBJECT_NULL
    let kr = IOServiceOpen(service, mach_task_self_, 1, &connect)
    IOObjectRelease(service)
    guard kr == KERN_SUCCESS else {
        fputs("hotkey: IOServiceOpen failed: \(kr)\n", stderr)
        return
    }
    defer { IOServiceClose(connect) }

    // Save current state, turn ON, wait 500ms, restore
    var wasOn = false
    IOHIDGetModifierLockState(connect, 1, &wasOn)
    IOHIDSetModifierLockState(connect, 1, true)
    fputs("hotkey: caps lock LED ON\n", stderr)
    usleep(500_000)
    IOHIDSetModifierLockState(connect, 1, wasOn)
    fputs("hotkey: caps lock LED restored\n", stderr)
}

// MARK: - Socket

func sendToggle() {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        fputs("hotkey: socket() failed\n", stderr)
        return
    }
    defer { close(fd) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)

    sockPath.withCString { cPath in
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            let dest = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: CChar.self)
            strncpy(dest, cPath, 103)
            dest[103] = 0
        }
    }

    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let rc = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            Darwin.connect(fd, sa, len)
        }
    }

    guard rc == 0 else {
        fputs("hotkey: connect failed — daemon not running?\n", stderr)
        return
    }

    "toggle".withCString { msg in
        _ = write(fd, msg, 6)
    }
    shutdown(fd, SHUT_WR)

    var buf = [UInt8](repeating: 0, count: 4096)
    let n = read(fd, &buf, buf.count)
    if n > 0, let resp = String(bytes: buf[0..<n], encoding: .utf8) {
        fputs("hotkey: \(resp)\n", stderr)
    }
}

// MARK: - Event Tap

let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = globalTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passRetained(event)
    }

    // Any normal key while right cmd held → not a solo tap
    if type == .keyDown || type == .keyUp {
        rightCmdPending = false
        return Unmanaged.passRetained(event)
    }

    if type == .flagsChanged {
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)
        let cmdDown = event.flags.contains(.maskCommand)
        let raw = event.flags.rawValue

        // Debug: log every modifier event
        fputs("hotkey: flags keycode=\(keycode)(0x\(String(keycode, radix: 16))) flags=0x\(String(raw, radix: 16)) cmd=\(cmdDown)\n", stderr)

        if keycode == kVK_RightCommand && cmdDown {
            // Right command pressed — mark pending
            rightCmdPending = true
        } else if keycode == kVK_RightCommand && !cmdDown && rightCmdPending {
            // Right command released solo — fire toggle
            rightCmdPending = false
            fputs("hotkey: TOGGLE FIRED\n", stderr)
            DispatchQueue.global(qos: .userInteractive).async {
                flashCapsLock()
                sendToggle()
            }
        } else {
            // Any other modifier changed — cancel
            rightCmdPending = false
        }
    }

    return Unmanaged.passRetained(event)
}

// MARK: - Main

let eventMask: CGEventMask =
    (1 << CGEventType.flagsChanged.rawValue) |
    (1 << CGEventType.keyDown.rawValue) |
    (1 << CGEventType.keyUp.rawValue)

guard let tap = CGEvent.tapCreate(
    tap: .cgSessionEventTap,
    place: .headInsertEventTap,
    options: .listenOnly,
    eventsOfInterest: eventMask,
    callback: tapCallback,
    userInfo: nil
) else {
    fputs("hotkey: event tap failed — grant Accessibility in System Settings > Privacy & Security.\n", stderr)
    exit(1)
}

globalTap = tap

let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)

// Check and request Accessibility permission (shows system prompt if missing)
let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
let trusted = AXIsProcessTrustedWithOptions(opts)
fputs("hotkey: AXIsProcessTrusted = \(trusted)\n", stderr)
if !trusted {
    fputs("hotkey: WARNING — no Accessibility permission. Events will NOT be received.\n", stderr)
    fputs("hotkey: Add /Users/aarnavbaddam/.screenask/hotkey in System Settings > Privacy & Security > Accessibility\n", stderr)
    // Keep running — user may grant permission while we're alive, but tap won't work until restart
}

fputs("hotkey: monitoring right command key\n", stderr)

signal(SIGTERM) { _ in exit(0) }
signal(SIGINT) { _ in exit(0) }

CFRunLoopRun()
