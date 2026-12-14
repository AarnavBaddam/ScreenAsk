import AppKit
import ServiceManagement
import SwiftUI

enum Install {
    static var runningFromDiskImage: Bool { Bundle.main.bundlePath.hasPrefix("/Volumes/") }

    /// Opened straight from a downloaded disk image: macOS runs a temporary hidden copy, so permissions and
    /// "open at login" wouldn't last. Dragging the app out in Finder ends that.
    static var translocated: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    /// Two copies (say, an update opened while the old version runs) would both answer the hotkey. The newest wins.
    static func quitOtherCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != getpid() }
        others.forEach { $0.terminate() }
        for _ in 0..<20 where others.contains(where: { kill($0.processIdentifier, 0) == 0 }) { usleep(100_000) }
    }

    /// Starts a fresh copy of the app (after it moves, or after Screen Recording is granted).
    /// `detach`: a disk image to eject afterwards. Paths reach the shell as data ($0, $DETACH), never as script text.
    static func relaunch(_ url: URL = Bundle.main.bundleURL, detach: String? = nil) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Wait for this copy to quit, then force a new process (-n): `open` alone may just focus one that's still running.
        var script = "for i in $(seq 50); do kill -0 $PPID 2>/dev/null || break; sleep 0.2; done; /usr/bin/open -n \"$0\""
        if let detach {
            script += "; sleep 2; /usr/bin/hdiutil detach -quiet \"$DETACH\""
            p.environment = ProcessInfo.processInfo.environment.merging(["DETACH": detach]) { $1 }
        }
        p.arguments = ["-c", script, url.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    static func moveToApplications() throws {
        let dest = URL(fileURLWithPath: "/Applications/ScreenAsk.app")
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) { try fm.trashItem(at: dest, resultingItemURL: nil) }  // older copy
        try fm.copyItem(at: Bundle.main.bundleURL, to: dest)
        let volume = "/Volumes/" + Bundle.main.bundlePath.dropFirst(9).prefix { $0 != "/" }
        relaunch(dest, detach: volume)
    }
}

struct OnboardingView: View {
    static var firstStep: Int {
        if Install.runningFromDiskImage || Install.translocated || License.needsName { return 0 }
        if !Keychain.hasKey { return License.name == nil ? 0 : 1 }
        return Screen.allowed ? 3 : 2
    }

    @State var step: Int
    let hotKeyOK: Bool
    var finish: (_ tryNow: Bool, _ launchAtLogin: Bool) -> Void

    @State private var key = ""
    @State private var keys = Keychain.keys()
    @State private var checking = false
    @State private var problem: String?
    @State private var allowed = Screen.allowed
    @State private var asked = false
    // On for a new user; after that, whatever it's set to now, so reopening Setup doesn't turn it back on.
    @State private var launchAtLogin = !UserDefaults.standard.bool(forKey: "onboarded") || SMAppService.mainApp.status == .enabled
    @State private var signingIn = Codex.signingIn
    @State private var clipboardSeen = -1
    @State private var name = License.name ?? ""
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(0..<4) { i in
                    Capsule().fill(i <= step ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(width: i == step ? 22 : 8, height: 8)
                }
            }
            .animation(.snappy, value: step)
            .padding(.top, 36)

            Group {
                switch step {
                case 0: welcome
                case 1: apiKey
                case 2: screenAccess
                default: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 44)
        }
        .frame(width: 540, height: 500)
        .onReceive(tick) { _ in
            allowed = Screen.allowed
            signingIn = Codex.signingIn
            // Copied a key in the browser? Fill it in so the user only has to press Continue.
            // Once per copy, or a key the user clears from the field would come straight back.
            let clipboard = NSPasteboard.general
            if step == 1, !checking, clipboard.changeCount != clipboardSeen {
                clipboardSeen = clipboard.changeCount
                if key.isEmpty, let clip = clipboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   clip.hasPrefix("sk-"), !clip.contains(" "), !keys.contains(clip) {
                    key = clip
                }
            }
        }
    }

    // MARK: steps

    private var welcome: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
            Text("Welcome to ScreenAsk").font(.largeTitle.bold())
            Text("Press **\(HotKey.label)** in any app. ScreenAsk takes a screenshot and asks ChatGPT about it.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Setup takes about a minute: connect ChatGPT, then allow screen access.")
                .font(.callout).foregroundStyle(.tertiary)
            Spacer()
            if Install.runningFromDiskImage {
                primary("Move to Applications and Continue") {
                    do { try Install.moveToApplications() } catch { problem = error.localizedDescription }
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            } else if Install.translocated {
                Text("First, move ScreenAsk to your Applications folder: quit, drag **ScreenAsk** onto **Applications** in the window you opened it from, then open it from Applications.")
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                primary("Quit ScreenAsk") { NSApp.terminate(nil) }
            } else {
                TextField("Your name", text: $name)
                    .textFieldStyle(.roundedBorder).frame(width: 260).controlSize(.large)
                    .onSubmit(getStarted)
                Text("ScreenAsk is licensed. It sends your name, a random ID for this Mac, and the app version to the developer's server once a day to check that your license is active. If the license ends, or ScreenAsk can't reach the server for 7 days, it stops answering. You can turn the check off in the menu bar under License Check.")
                    .font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 36)
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 36)
                }
                primary("Get Started", getStarted)
                    .disabled(checking || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.bottom, 36)
    }

    private var apiKey: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text("Connect OpenAI").font(.title.bold())
            Text("ScreenAsk sends your questions to OpenAI's API. The API is billed separately: pay as you go, and ChatGPT Plus doesn't include it.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Link("1. Create an API key at platform.openai.com ↗",
                 destination: URL(string: "https://platform.openai.com/api-keys")!)
            Text("2. Copy it. ScreenAsk fills it in automatically.").foregroundStyle(.secondary)
            if !keys.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(keys.enumerated()), id: \.element) { i, k in
                        HStack {
                            Image(systemName: "key.fill").foregroundStyle(.secondary)
                            Text(Keychain.masked(k)).font(.system(.body, design: .monospaced))
                            if i == Keychain.activeIndex % keys.count {
                                Text("In use").font(.caption).foregroundStyle(.green)
                            }
                            Spacer()
                            Button { removeKey(k) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this key")
                        }
                        .padding(.vertical, 5).padding(.horizontal, 10)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            }
            HStack {
                SecureField(keys.isEmpty ? "sk-…" : "Add another key (optional)", text: $key)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                    .onSubmit { addKey() }
                Button("Add") { addKey() }.controlSize(.large).disabled(key.isEmpty || checking)
                if checking || signingIn { ProgressView().controlSize(.small) }
            }
            if signingIn {
                Text("Finish signing in to ChatGPT in your browser.").font(.callout).foregroundStyle(.secondary)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
            }
            Text("With more than one key, ScreenAsk switches to the next one by itself when a key hits its limit. Keys are stored in your Mac's Keychain and sent only to OpenAI.")
                .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack {
                back
                Spacer()
                Button(signingIn ? "Cancel Sign-In" : "Use Codex Sign-In Instead") {
                    if signingIn { return Codex.cancelSignIn() }
                    signingIn = true
                    problem = nil
                    Task {
                        if let error = await Codex.enable() {
                            problem = error
                        } else if step == 1 {  // still here, not gone Back
                            step = allowed ? 3 : 2
                        }
                        signingIn = false
                    }
                }
                .disabled(checking)
                .help("Opens ChatGPT sign-in in your browser (codex-p). No API key or billing needed.")
                primary("Continue") { if key.isEmpty { useKeys() } else { addKey(then: useKeys) } }
                    .disabled((keys.isEmpty && key.isEmpty) || checking || signingIn)
            }
        }
        .padding(.bottom, 30)
    }

    private var screenAccess: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text("Allow Screen Access").font(.title.bold())
            Text("macOS needs your OK before ScreenAsk can see your screen. It only takes screenshots when you press the hotkey or while Watch is on.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if allowed {
                Label("Screen access is on", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.title3)
            } else {
                // Reset only on the first click: later ones must not undo a switch the user just turned on.
                Button("Open System Settings") { Screen.requestAccess(reset: !asked); asked = true }
                    .controlSize(.large)
                if asked {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Turn on **ScreenAsk** in the list.")
                        Text("2. If macOS offers **Quit & Reopen**, click it. Setup continues where you left off.")
                        Text("3. If it doesn't, click **Relaunch** below.")
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack {
                back
                Spacer()
                if allowed {
                    primary("Continue") { step = 3 }
                } else {
                    Button("Relaunch") { Install.relaunch() }.controlSize(.large)
                }
            }
        }
        .padding(.bottom, 36)
    }

    private var done: some View {
        VStack(spacing: 16) {
            Spacer()
            Text("You're All Set").font(.largeTitle.bold())
            HStack(spacing: 8) {
                ForEach(["⌥", "⇧", "Space"], id: \.self) { k in
                    Text(k).font(.system(size: 22, weight: .medium, design: .rounded))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary))
                }
            }
            Text("Press it in any app, type a question, and press Return. Press Return with no question to get a description of your screen.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if !hotKeyOK {
                Label("Another app is using \(HotKey.label). Use the menu bar icon instead, or quit that app and reopen ScreenAsk.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
            Text("Can't use the hotkey? Choose **Start Watching** from the eye icon in the menu bar. ScreenAsk then answers each time your screen changes, until you stop it.")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary)
            Toggle("Open ScreenAsk when I log in", isOn: $launchAtLogin)
            Spacer()
            HStack {
                Button("Done") { finish(false, launchAtLogin) }.controlSize(.large)
                primary("Try It Now") { finish(true, launchAtLogin) }
            }
        }
        .padding(.bottom, 36)
    }

    // MARK: helpers

    private var back: some View {
        Button("Back") { problem = nil; step -= 1 }.controlSize(.large)
    }

    private func primary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).keyboardShortcut(.defaultAction).controlSize(.large)
    }

    private func removeKey(_ k: String) {
        keys.removeAll { $0 == k }
        Keychain.setKeys(keys)
    }

    /// Welcome: registers the name with the license server, then continues.
    private func getStarted() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !checking else { return }
        checking = true
        problem = nil
        Task {
            if let error = await License.activate(name: trimmed) {
                problem = error
            } else {
                step = !Keychain.hasKey ? 1 : (allowed ? 3 : 2)
            }
            checking = false
        }
    }

    private func useKeys() {
        Settings.useCodex = false
        problem = nil
        step = allowed ? 3 : 2
    }

    private func addKey(then next: (() -> Void)? = nil) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !checking else { return }
        if keys.contains(trimmed) { key = ""; problem = "That key is already saved."; return }
        checking = true
        problem = nil
        Task {
            do {
                try await OpenAI.check(key: trimmed)
                guard Keychain.setKeys(keys + [trimmed]) else { throw AppError("Couldn't save the key to your Keychain.") }
                keys.append(trimmed)
                key = ""
                next?()
            } catch {
                problem = (error as? URLError) != nil
                    ? "Couldn't reach OpenAI. Check your internet connection." : error.localizedDescription
            }
            checking = false
        }
    }
}
