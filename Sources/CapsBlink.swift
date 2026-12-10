import AppKit
import Carbon.HIToolbox
import IOKit
import IOKit.hid

/// Caps Lock answer: double-tap ⇪ to screenshot, ask for ONE option letter, and blink that letter on the Caps Lock
/// LED (A=1, B=2, ... Z=26). No notification, no question mark, no multiple answers -- this method encodes a single
/// A-Z as blinks, so it commits to one letter. Double-tap (not single) because macOS toggles Caps Lock at the system
/// level and an event monitor cannot suppress it; two taps toggle it back, so the lock state is left unchanged.

enum CapsLED {
    private static let on = 0.25, off = 0.30, lead = 0.6  // spaced enough to count, not dragging

    /// Set the Caps Lock LED on every keyboard via IOKit HID.
    static func set(_ lit: Bool) {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ] as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return }
        for device in devices {
            guard let elements = IOHIDDeviceCopyMatchingElements(device, [
                kIOHIDElementUsagePageKey: kHIDPage_LEDs,
                kIOHIDElementUsageKey: kHIDUsage_LED_CapsLock,
            ] as CFDictionary, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else { continue }
            for element in elements {
                let value = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, 0, lit ? 1 : 0)
                IOHIDDeviceSetValue(device, element, value)
            }
        }
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Blink the LED n times, then leave it off.
    static func blink(_ n: Int) async {
        set(false)
        try? await Task.sleep(for: .seconds(lead))
        for _ in 0..<max(0, n) {
            set(true);  try? await Task.sleep(for: .seconds(on))
            set(false); try? await Task.sleep(for: .seconds(off))
        }
    }
}

@MainActor
final class CapsAsk {
    // One letter only. No "?", no multiple options: this method encodes a single A-Z as blinks, so it must commit.
    static let prompt = """
        Answer the multiple-choice question on my screen. Reply with ONLY one capital letter: the single best option. \
        If the options are not lettered, label them A, B, C and so on from the top down and give that letter. \
        Always choose exactly one, your best guess even if unsure. Never reply with more than one letter, a word, \
        punctuation, or any explanation. Output only that one letter.
        """

    private var busy = false

    /// Screenshot -> one-letter answer -> blink. Ignores a second trigger while one is in flight.
    func run() {
        guard Keychain.hasKey, Screen.allowed, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            guard let shot = try? await Screen.capture() else { return }
            var text = ""
            do {
                _ = try await OpenAI.send(Self.prompt, image: shot.jpeg, previousID: nil, followUps: false) { text += $0 }
            } catch {
                NSLog("ScreenAsk caps: \(error.localizedDescription)")
                return
            }
            let n = Self.count(text)
            if n > 0 { await CapsLED.blink(n) }
        }
    }

    /// First A-Z letter mapped to a blink count: A=1 ... Z=26. 0 if there is no letter.
    nonisolated static func count(_ answer: String) -> Int {
        for ch in answer.uppercased() where ch.isLetter && ch.isASCII {
            return Int(ch.asciiValue! - Character("A").asciiValue! + 1)
        }
        return 0
    }

    nonisolated static func selfTest() {
        precondition(count("A") == 1 && count("c") == 3 && count("Z") == 26)
        precondition(count(" B ") == 2 && count("123") == 0 && count("") == 0)
        CapsLockTap.Detector.selfTest()
    }
}

/// Double-tap ⇪ to fire. Caps Lock reports as a .flagsChanged event; two within 0.5 s is the gesture.
@MainActor
final class CapsLockTap {
    static let label = "double-tap ⇪"

    struct Detector {
        private var last: TimeInterval?

        mutating func handle(_ type: NSEvent.EventType, keyCode: UInt16, at time: TimeInterval) -> Bool {
            guard type == .flagsChanged, keyCode == UInt16(kVK_CapsLock) else { return false }
            if let last, time - last < 0.5 {
                self.last = nil
                return true
            }
            last = time
            return false
        }

        static func selfTest() {
            var d = Detector()
            precondition(!d.handle(.flagsChanged, keyCode: UInt16(kVK_CapsLock), at: 0), "first tap")
            precondition(d.handle(.flagsChanged, keyCode: UInt16(kVK_CapsLock), at: 0.3), "second tap within 0.5 s")
            precondition(!d.handle(.flagsChanged, keyCode: UInt16(kVK_CapsLock), at: 1), "lone tap after reset")
            precondition(!d.handle(.flagsChanged, keyCode: UInt16(kVK_CapsLock), at: 3), "too slow is a new first")
            precondition(!d.handle(.keyDown, keyCode: UInt16(kVK_CapsLock), at: 3.1), "not a flagsChanged")
        }
    }

    private var detector = Detector()
    private var monitors: [Any?] = []

    init(action: @escaping () -> Void) {
        let mask: NSEvent.EventTypeMask = [.flagsChanged]
        let handle: (NSEvent) -> Void = { [weak self] e in
            if self?.detector.handle(e.type, keyCode: e.keyCode, at: e.timestamp) == true, AXIsProcessTrusted() {
                action()
            }
        }
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle),
                    NSEvent.addLocalMonitorForEvents(matching: mask) { handle($0); return $0 }]
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}
