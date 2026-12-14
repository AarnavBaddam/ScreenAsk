import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
import Security
import UserNotifications

enum Branding {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "ScreenAsk"
}

struct AppError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// OpenAI API keys live in the login Keychain as a JSON list, never in a plain file.
enum Keychain {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.screenask.openai-key",
    ]
    /// Items written by this version. Older ones have no account, and macOS may not let this build read or replace them.
    private static let own = base.merging([kSecAttrAccount as String: "keys"]) { $1 }

    /// Never show macOS's "wants to use your confidential information" dialog: an unreadable key counts as no key.
    static func neverPrompt() { SecKeychainSetUserInteractionAllowed(false) }

    static func keys() -> [String] { read(own) ?? read(base) ?? [] }

    private static func read(_ item: [String: Any]) -> [String]? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let raw = String(data: data, encoding: .utf8) else { return nil }
        return decode(raw)
    }

    /// Version 1 stored one bare key; later versions store a JSON array.
    static func decode(_ raw: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? [raw]
    }

    @discardableResult
    static func setKeys(_ keys: [String]) -> Bool {
        SecItemDelete(own as CFDictionary)
        SecItemDelete(base as CFDictionary)  // the older item, if macOS allows it
        if keys.isEmpty { return true }
        var query = own
        query[kSecValueData as String] = try! JSONEncoder().encode(keys)
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    /// Ready to answer: a key is saved, or answers go through the Codex sign-in (codex-p), which needs none.
    static var hasKey: Bool { Settings.useCodex || !keys().isEmpty }

    /// Index of the key that worked last, so a key that hit its limit isn't retried first every time.
    static var activeIndex: Int {
        get { UserDefaults.standard.integer(forKey: "activeKey") }
        set { UserDefaults.standard.set(newValue, forKey: "activeKey") }
    }

    static func masked(_ key: String) -> String { "sk-…" + key.suffix(4) }
}

struct Shot {
    let image: CGImage
    let jpeg: Data
}

enum Notify {
    static func request() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            NSLog("ScreenAsk notifications: granted=\(granted) error=\(error?.localizedDescription ?? "none")")
        }
    }

    static func post(_ body: String) {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard Settings.toastPosition == .system else { Task { @MainActor in Toast.enqueue(text) }; return }
        let content = UNMutableNotificationContent()
        content.title = Branding.name
        content.body = text
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { NSLog("ScreenAsk notify post failed: \(error.localizedDescription)") }
        }
    }

    /// Takes down everything ScreenAsk has on screen or queued, in both notification styles.
    static func clear() {
        Task { @MainActor in Toast.clear() }  // after any post() already on its way
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    /// Posts a test notification, or asks for permission and reports via an alert if it's been denied.
    static func test() {
        guard Settings.toastPosition == .system else { return post("Test notification — notifications are working.") }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral:
                    post("Test notification — notifications are working.")
                case .denied:
                    let alert = NSAlert()
                    alert.messageText = "Notifications are turned off"
                    alert.informativeText = "Turn on notifications for \(Branding.name) in System Settings › Notifications, then try again."
                    alert.addButton(withTitle: "Open Notification Settings")
                    alert.addButton(withTitle: "Cancel")
                    NSApp.activate()
                    if alert.runModal() == .alertFirstButtonReturn {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                default:  // notDetermined: first time — ask, then post on grant
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                        if granted { post("Test notification — notifications are working.") }
                    }
                }
            }
        }
    }

    /// Splits off a model-emitted `NOTIFY:` line from the answer shown on screen.
    /// Returns the answer without that line, and the notification text (nil when none).
    static func split(_ answer: String) -> (shown: String, note: String?) {
        var note: String?
        var kept: [Substring] = []
        for line in answer.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let r = trimmed.range(of: "NOTIFY:", options: .caseInsensitive), r.lowerBound == trimmed.startIndex {
                note = String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                kept.append(line)
            }
        }
        // A model that copies the instruction back has given no answer: don't show the instruction as one.
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        if let n = note, plain(n).isEmpty || plain(n) == plain(Settings.notifyInstruction) { note = nil }
        return (kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), note)
    }
}

enum Screen {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// `reset`: first clear ScreenAsk's own entry. macOS ties the permission to the app's signature, so an entry left by a
    /// differently signed version shows as on in Settings but never applies to this one, however often the user relaunches.
    static func requestAccess(reset: Bool) {
        if reset { resetPermission("ScreenCapture") }
        _ = CGRequestScreenCaptureAccess()  // adds ScreenAsk to the Settings list
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    static func resetPermission(_ service: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, id]
        do { try p.run(); p.waitUntilExit() } catch { NSLog("ScreenAsk permission reset: \(error)") }
    }

    /// Captures the main display without ScreenAsk's own windows, so the answer panel never shows up in what it sends.
    /// shortcut: main display only; add a display picker if multi-monitor use matters.
    static func capture() async throws -> Shot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
            ?? content.displays.first else { throw AppError("No display found.") }
        let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let config = SCStreamConfiguration()
        // Point size, not Retina pixels: text stays readable and the upload is about 3x smaller, so answers come faster.
        config.width = Int(filter.contentRect.width)
        config.height = Int(filter.contentRect.height)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let jpeg = NSBitmapImageRep(cgImage: image)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw AppError("Couldn't encode the screenshot.")
        }
        return Shot(image: image, jpeg: jpeg)
    }

    static let gridWidth = 64, gridHeight = 40

    /// A 64×40 grayscale thumbnail, cheap to compare between screenshots.
    static func fingerprint(_ image: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: gridWidth * gridHeight)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: gridWidth, height: gridHeight, bitsPerComponent: 8,
                                bytesPerRow: gridWidth, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: gridWidth, height: gridHeight))
        }
        return px
    }

    /// True when enough of the screen changed to be worth a new answer.
    /// Skips the top 2 rows (menu bar clock) and ignores small flickers.
    static func differs(_ a: [UInt8], _ b: [UInt8]?) -> Bool {
        guard let b, a.count == b.count else { return true }
        let changed = zip(a, b).dropFirst(gridWidth * 2).filter { abs(Int($0) - Int($1)) > 10 }.count
        return changed >= 3
    }
}

/// Global hotkey via Carbon: works in every app and needs no Accessibility permission.
final class HotKey {
    static let label = "⌥⇧Space"
    private static var action: (() -> Void)?
    private var ref: EventHotKeyRef?
    let ok: Bool

    init(action: @escaping () -> Void) {
        HotKey.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x5341_534B), id: 1)  // 'SASK'
        ok = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey | shiftKey), id,
                                 GetApplicationEventTarget(), 0, &ref) == noErr
    }
}

/// Tap right ⌘ alone to toggle. Carbon hotkeys can't be a lone modifier, so this watches events, which needs Accessibility.
@MainActor
final class RightCommandTap {
    static let label = "right ⌘"

    /// A tap is right ⌘ pressed and released quickly with nothing else in between.
    struct Detector {
        private var down: TimeInterval?

        mutating func handle(_ type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags,
                             at time: TimeInterval) -> Bool
        {
            guard type == .flagsChanged, keyCode == UInt16(kVK_RightCommand) else { down = nil; return false }
            if flags.rawValue & 0x10 != 0 {  // NX_DEVICERCMDKEYMASK: right ⌘ itself, not the left one
                let alone = flags.intersection([.shift, .control, .option, .function]).isEmpty && flags.rawValue & 0x08 == 0
                down = alone ? time : nil
                return false
            }
            defer { down = nil }
            return down.map { time - $0 < 0.5 } ?? false
        }

        static func selfTest() {
            var d = Detector()
            let right: NSEvent.ModifierFlags = [.command, .init(rawValue: 0x10)]
            func cmd(_ flags: NSEvent.ModifierFlags, _ t: TimeInterval) -> Bool {
                d.handle(.flagsChanged, keyCode: 54, flags: flags, at: t)
            }
            precondition(!cmd(right, 0) && cmd([], 0.1), "tap")
            precondition(!cmd(right, 1) && !cmd([], 2), "long hold")
            _ = cmd(right, 3)
            _ = d.handle(.keyDown, keyCode: 8, flags: right, at: 3.1)
            precondition(!cmd([], 3.2), "shortcut like ⌘C")
            precondition(!cmd(right.union(.shift), 4) && !cmd(.shift, 4.1), "with another modifier")
            precondition(!cmd(right.union(.init(rawValue: 0x08)), 5) && !cmd([.command, .init(rawValue: 0x08)], 5.1), "with left ⌘")
        }
    }

    private var detector = Detector()
    private var monitors: [Any?] = []

    init(action: @escaping () -> Void) {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let handle: (NSEvent) -> Void = { [weak self] e in
            let keyCode = e.type == .flagsChanged || e.type == .keyDown ? e.keyCode : 0
            // Untrusted apps may not see other keys, so a shortcut would look like a tap.
            if self?.detector.handle(e.type, keyCode: keyCode, flags: e.modifierFlags, at: e.timestamp) == true,
               AXIsProcessTrusted() { action() }
        }
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle),
                    NSEvent.addLocalMonitorForEvents(matching: mask) { handle($0); return $0 }]
    }

    /// Shows the system's "allow Accessibility" dialog, the first time Watch starts. The tap is optional: don't nag at every launch.
    static func askForAccessOnce() {
        let d = UserDefaults.standard
        guard !AXIsProcessTrusted(), !d.bool(forKey: "askedAccessibility") else { return }
        d.set(true, forKey: "askedAccessibility")
        Screen.resetPermission("Accessibility")  // see requestAccess(reset:)
        // String form of kAXTrustedCheckOptionPrompt.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}

enum OpenAI {
    static let model = "gpt-5.5"
    static let instructions = """
        The user wants help with a screenshot of their Mac screen. \
        Answer directly and concisely. Refer to what is visible. Use Markdown sparingly. \
        If the user asks you to tell or notify them something specific (for example "tell me X in the notification"), \
        put exactly that text on its own line starting with NOTIFY: at the end of your reply. \
        Include a NOTIFY: line only when the user asked to be told or notified something.
        """

    enum Event: Equatable { case id(String), text(String) }

    /// The key itself is the problem (revoked, out of quota, rate limited): another key may work.
    struct KeyFailure: LocalizedError {
        let errorDescription: String?
    }

    /// Confirms the key works and can use the model before we save it.
    static func check(key: String) async throws {
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models/\(model)")!)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return
        case 401: throw AppError("OpenAI rejected that key. Copy it again and paste the whole thing.")
        case 404: throw AppError("This key can't use \(model) yet. Add billing at platform.openai.com, then try again.")
        case let code: throw AppError(errorMessage(data) ?? "OpenAI returned HTTP \(code).")
        }
    }

    static func errorMessage(_ data: Data) -> String? {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (obj?["error"] as? [String: Any])?["message"] as? String
    }

    /// Parses one server-sent-event line from the Responses API stream.
    static func parse(_ line: String) throws -> Event? {
        guard line.hasPrefix("data: "),
              let obj = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8))) as? [String: Any]
        else { return nil }
        let response = obj["response"] as? [String: Any]
        switch obj["type"] as? String {
        case "response.created":
            return (response?["id"] as? String).map(Event.id)
        case "response.output_text.delta", "response.refusal.delta":
            return (obj["delta"] as? String).map(Event.text)
        case "error":
            throw AppError(obj["message"] as? String
                ?? (obj["error"] as? [String: Any])?["message"] as? String ?? "OpenAI error")
        case "response.failed":
            throw AppError((response?["error"] as? [String: Any])?["message"] as? String ?? "The request failed.")
        default:
            return nil
        }
    }

    /// Streams one answer with one key. Follow-ups pass previousID and no image: OpenAI keeps the context.
    static func ask(_ question: String, image: Data?, previousID: String?, key: String)
        -> AsyncThrowingStream<Event, Error>
    {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    var content: [[String: Any]] = [["type": "input_text", "text": question]]
                    if let image {
                        content.append(["type": "input_image",
                                        "image_url": "data:image/jpeg;base64,\(image.base64EncodedString())"])
                    }
                    var body: [String: Any] = [
                        "model": model, "stream": true, "instructions": instructions,
                        "input": [["role": "user", "content": content]],
                    ]
                    if let previousID { body["previous_response_id"] = previousID }

                    var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
                    req.httpMethod = "POST"
                    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else {
                        var data = Data()
                        for try await b in bytes { data.append(b) }
                        let message = errorMessage(data) ?? "OpenAI returned HTTP \(code)."
                        throw [401, 403, 429].contains(code) ? KeyFailure(errorDescription: message) : AppError(message)
                    }
                    for try await line in bytes.lines {
                        if let event = try parse(line) { cont.yield(event) }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Asks with the active key; if that key is out of quota, rate limited or revoked, moves on to the next.
    /// Returns the response id for follow-ups.
    @MainActor
    static func send(_ question: String, image: Data, previousID: String?, followUps: Bool = true,
                     onText: (String) -> Void) async throws -> String?
    {
        // A conversation started the other way (API key or Codex) can't be continued: start over with the screenshot.
        let previousID = previousID.flatMap { $0.hasPrefix("resp_") == Settings.useCodex ? nil : $0 }
        if Settings.useCodex {
            return try await Codex.send(question, image: image, previousID: previousID, keep: followUps, onText: onText)
        }
        let keys = Keychain.keys()
        guard !keys.isEmpty else { throw AppError("No API key saved. Open Setup from the menu bar icon.") }
        var failure: Error = AppError("No key worked.")
        for attempt in 0..<keys.count {
            let index = (Keychain.activeIndex + attempt) % keys.count
            // Another key may belong to another project that can't see the earlier conversation: resend the screenshot.
            let previous = attempt == 0 ? previousID : nil
            do {
                var id: String?
                for try await event in ask(question, image: previous == nil ? image : nil,
                                           previousID: previous, key: keys[index]) {
                    switch event {
                    case .id(let x): id = x
                    case .text(let t): onText(t)
                    }
                }
                try Task.checkCancellation()  // a cancelled stream just ends, which would look like a finished answer
                Keychain.activeIndex = index
                return id
            } catch let error as KeyFailure {
                NSLog("ScreenAsk: key \(Keychain.masked(keys[index])) failed, trying next: \(error.localizedDescription)")
                failure = error
            }
        }
        if keys.count == 1 { throw failure }
        throw AppError("All \(keys.count) API keys failed. Last error: \(failure.localizedDescription)")
    }

    static func selfTest() {
        precondition(try! parse(#"data: {"type":"response.output_text.delta","delta":"Hi"}"#) == .text("Hi"))
        precondition(try! parse(#"data: {"type":"response.refusal.delta","delta":"No"}"#) == .text("No"))
        precondition(try! parse(#"data: {"type":"response.created","response":{"id":"resp_1"}}"#) == .id("resp_1"))
        precondition(try! parse("event: response.output_text.delta") == nil)
        precondition(try! parse(#"data: {"type":"response.completed","response":{}}"#) == nil)
        do {
            _ = try parse(#"data: {"type":"error","message":"bad key"}"#)
            preconditionFailure("error event did not throw")
        } catch {
            precondition(error.localizedDescription == "bad key")
        }

        precondition(Notify.split("Done.\nNOTIFY: build passed").shown == "Done.")
        precondition(Notify.split("Done.\nNOTIFY: build passed").note == "build passed")
        precondition(Notify.split("plain answer").note == nil)
        precondition(Notify.split("a\nnotify: lower works\nb").note == "lower works")
        precondition(Notify.split("a\nnotify: lower works\nb").shown == "a\nb")

        let savedNote = Settings.notifyInstruction
        Settings.notifyInstruction = ""
        precondition(Settings.compose("x") == "x")
        Settings.notifyInstruction = "say hi"
        precondition(Settings.compose("x").hasSuffix("Instruction: say hi"))
        precondition(Notify.split("Hi.\nNOTIFY: Say hi").note == nil, "echoed instruction is not an answer")
        precondition(Notify.split("Hi.\nNOTIFY: hello").note == "hello")
        Settings.notifyInstruction = savedNote

        precondition(Keychain.decode("sk-old") == ["sk-old"])
        precondition(Keychain.decode(#"["sk-a","sk-b"]"#) == ["sk-a", "sk-b"])

        let w = Screen.gridWidth, blank = [UInt8](repeating: 100, count: w * Screen.gridHeight)
        func with(_ cells: [Int]) -> [UInt8] { var a = blank; cells.forEach { a[$0] = 200 }; return a }
        precondition(!Screen.differs(blank, blank))
        precondition(Screen.differs(blank, nil))
        precondition(!Screen.differs(with([w * 10]), blank), "one flickering cell is noise")
        precondition(!Screen.differs(with([1, 2, 3, w + 5]), blank), "menu bar rows are ignored")
        precondition(Screen.differs(with(Array(w * 10 ..< w * 10 + 8)), blank), "a real change counts")
        Codex.selfTest()
        Toast.selfTest()
        WatchModel.selfTest()
        RightCommandTap.Detector.selfTest()
        print("selftest ok")
    }
}
