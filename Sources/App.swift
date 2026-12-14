import AppKit
import ServiceManagement
import SwiftUI

@main @MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { OpenAI.selfTest(); return }
        Keychain.neverPrompt()
        let app = NSApplication.shared
        Install.quitOtherCopies()
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
        withExtendedLifetime(delegate) { app.run() }
    }

    private var statusItem: NSStatusItem!
    private var watchItem: NSMenuItem!
    private var hotKey: HotKey!
    private var watchTap: RightCommandTap!
    private var onboarding: NSWindow?
    private var settingsWindow: NSWindow?
    private var panel: AskPanel?
    private var askModel: AskModel?
    private var watchModel: WatchModel?
    private var capturing = false
    private var checkingLicense = false

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "ScreenAsk")

        hotKey = HotKey { [weak self] in self?.ask() }
        watchTap = RightCommandTap { [weak self] in self?.toggleWatch() }
        if Settings.toastPosition == .system { Notify.request() }  // ScreenAsk's own notifications need no permission
        NSApp.mainMenu = editMenu()

        let menu = NSMenu()
        menu.addItem(item("Ask About My Screen  \(HotKey.label)", #selector(ask)))
        watchItem = item("Start Watching  \(RightCommandTap.label)", #selector(toggleWatch))
        menu.addItem(watchItem)
        menu.addItem(item("Test Notification", #selector(testNotification)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(showSettings), key: ",", target: nil))
        menu.addItem(item("API Keys…", #selector(showKeys)))
        menu.addItem(item("Use Codex Sign-In (codex-p)", #selector(toggleCodex)))
        menu.addItem(item("License Check", #selector(toggleLicenseCheck)))
        menu.addItem(item("Setup…", #selector(showSetup)))
        menu.addItem(.separator())
        menu.addItem(item("Quit ScreenAsk", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        statusItem.menu = menu

        if !UserDefaults.standard.bool(forKey: "onboarded") || !Keychain.hasKey || !Screen.allowed
            || Install.runningFromDiskImage || Install.translocated || License.needsName
        {
            showOnboarding()
        }

        // License: check at launch, then daily. Timers stop while the Mac sleeps, so look hourly whether a day has passed.
        checkLicense()
        licenseTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in if License.checkDue { self?.checkLicense() } }
        }
    }
    private var licenseTimer: Timer?

    /// A lapsed license stops Watch.
    private func checkLicense() {
        Task {
            await License.check()
            if !License.allowed, watchModel != nil { toggleWatch() }
        }
    }

    /// Runs `action` if the license allows it. If not, asks the server again first: it may have been renewed since the last check.
    private func whenLicensed(_ action: @escaping () -> Void) {
        if License.allowed { return action() }
        if License.needsName { return showOnboarding(step: 0) }
        guard !checkingLicense else { return }
        checkingLicense = true
        Task {
            await License.check()
            checkingLicense = false
            if License.allowed { action() } else { showLicenseBlocked() }
        }
    }

    /// Never visible (ScreenAsk has no menu bar of its own), but ⌘V, ⌘C, ⌘W and so on only work if a menu defines them.
    private func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [
            ("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"),
            ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a"),
            ("Close", #selector(NSWindow.performClose(_:)), "w"),
        ] {
            edit.addItem(NSMenuItem(title: title, action: action, keyEquivalent: key))  // no target: the focused field
        }
        let main = NSMenu(), holder = NSMenuItem()
        holder.submenu = edit
        main.addItem(holder)
        return main
    }

    /// Brings ScreenAsk forward first; otherwise the alert can open behind the app in use.
    @discardableResult
    private func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }

    /// Opening the app again from Finder or Spotlight shows Setup instead of doing nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showOnboarding()
        return false
    }

    // MARK: hotkey

    @objc func ask() {
        if let panel, panel.isVisible { panel.close(); return }  // hotkey toggles
        whenLicensed { [weak self] in self?.openPanel() }
    }

    private func openPanel() {
        guard Keychain.hasKey, Screen.allowed else { showOnboarding(); return }
        guard !capturing, panel == nil else { return }  // a second press while the screenshot is taken would open a second panel
        capturing = true
        Task {
            defer { capturing = false }
            let shot: Shot
            do { shot = try await Screen.capture() } catch {
                run(NSAlert(error: error))
                return
            }
            guard let f = NSScreen.underMouse?.visibleFrame else { return }
            let model = AskModel(image: shot.jpeg)
            let p = makePanel(AskView(model: model) { [weak self] in self?.panel?.close() })
            // Upper third of the screen under the mouse, like Spotlight.
            p.setFrameTopLeftPoint(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - f.height * 0.22))
            p.makeKeyAndOrderFront(nil)
            panel = p
            askModel = model
        }
    }

    // MARK: watch mode

    @objc func toggleWatch() {
        if let watchModel {
            watchModel.stop()
            self.watchModel = nil
            setWatching(false)
            Notify.clear()
            return
        }
        whenLicensed { [weak self] in self?.startWatch() }
    }

    private func startWatch() {
        guard watchModel == nil else { return }
        guard Keychain.hasKey, Screen.allowed else { showOnboarding(); return }
        RightCommandTap.askForAccessOnce()
        let model = WatchModel()  // headless: no window, just notifications
        model.start()
        watchModel = model
        setWatching(true)  // the red eye says it's on; the first notification is an answer
    }

    private func setWatching(_ on: Bool) {
        watchItem.title = "\(on ? "Stop" : "Start") Watching  \(RightCommandTap.label)"
        statusItem.button?.image = NSImage(systemSymbolName: on ? "eye.fill" : "eye",
                                           accessibilityDescription: on ? "ScreenAsk is watching" : "ScreenAsk")
        statusItem.button?.contentTintColor = on ? .systemRed : nil
    }

    // MARK: setup

    @objc func testNotification() { Notify.test() }

    @objc func showSetup() { showOnboarding() }
    @objc func showKeys() { showOnboarding(step: 1) }

    /// Shown when the license blocks answers. Offers Setup, where the license can be renewed.
    func showLicenseBlocked() {
        let alert = NSAlert()
        alert.messageText = "ScreenAsk license"
        alert.informativeText = License.blockedMessage
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Setup…")
        if run(alert) == .alertSecondButtonReturn { showOnboarding(step: 0) }
    }

    /// Menu: turns the license check on or off. Off also turns off the enforcement.
    @objc func toggleLicenseCheck() {
        if License.enabled {
            let alert = NSAlert()
            alert.messageText = "Turn off the license check?"
            alert.informativeText = "ScreenAsk will run without checking your license, and the developer's license controls will no longer apply to this copy."
            alert.addButton(withTitle: "Turn Off")
            alert.addButton(withTitle: "Cancel")
            guard run(alert) == .alertFirstButtonReturn else { return }
            License.enabled = false
        } else {
            License.enabled = true
            if License.needsName { showOnboarding(step: 0) } else { checkLicense() }
        }
    }

    @objc func toggleCodex() {
        if Codex.signingIn { Codex.cancelSignIn(); return }
        if Settings.useCodex {
            Settings.useCodex = false
            if !Keychain.hasKey { showOnboarding(step: 1) }  // switched off with no key saved
            return
        }
        Task { @MainActor in  // turning on: sign in with ChatGPT (OAuth) first if needed
            if let problem = await Codex.enable(), problem != Codex.cancelled {
                let alert = NSAlert()
                alert.messageText = "Couldn't turn on Codex sign-in"
                alert.informativeText = problem
                run(alert)
            }
        }
    }

    /// Keeps the codex-p checkmark current, however it was last changed (menu or Setup).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleCodex) {
            menuItem.state = Settings.useCodex ? .on : .off
            menuItem.title = Codex.signingIn ? "Cancel Codex Sign-In" : "Use Codex Sign-In (codex-p)"
        }
        if menuItem.action == #selector(toggleLicenseCheck) { menuItem.state = License.enabled ? .on : .off }
        return true
    }

    @objc func showSettings() {
        NSApp.activate()
        if let settingsWindow { settingsWindow.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 430),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "\(Branding.name) Settings"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentView = NSHostingView(rootView: SettingsView { [weak w] in w?.close() })
        w.center()
        w.makeKeyAndOrderFront(nil)
        settingsWindow = w
    }

    func showOnboarding(step: Int? = nil) {
        NSApp.activate()
        onboarding?.close()  // reopen at the requested step
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 500),
                         styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentView = NSHostingView(rootView: OnboardingView(
            step: step ?? OnboardingView.firstStep, hotKeyOK: hotKey.ok
        ) { [weak self] tryNow, launchAtLogin in
            self?.finishOnboarding(tryNow: tryNow, launchAtLogin: launchAtLogin)
        })
        w.center()
        w.makeKeyAndOrderFront(nil)
        onboarding = w
    }

    private func finishOnboarding(tryNow: Bool, launchAtLogin: Bool) {
        UserDefaults.standard.set(true, forKey: "onboarded")
        do {
            if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("ScreenAsk login item: \(error)")  // not fatal: the app still works this session
        }
        onboarding?.close()
        NSApp.hide(nil)  // hand focus back to the app the user was in
        if tryNow { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.ask() } }
    }

    func windowWillClose(_ note: Notification) {
        guard let w = note.object as? NSWindow else { return }
        if w === onboarding { onboarding = nil }
        if w === settingsWindow { settingsWindow = nil }
        if w === panel { askModel?.cancel(); askModel = nil; panel = nil }
    }

    // MARK: helpers

    /// Floating panel that types without pulling focus from the app you were in, on every Space.
    private func makePanel(_ view: some View) -> AskPanel {
        let p = AskPanel(contentRect: .zero,
                         styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        [.closeButton, .miniaturizeButton, .zoomButton].forEach { p.standardWindowButton($0)?.isHidden = true }
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.delegate = self
        let host = NSHostingController(rootView: view)
        host.sizingOptions = .preferredContentSize
        p.contentViewController = host
        p.layoutIfNeeded()
        NSApp.unhideWithoutActivation()  // Setup hides the app; a hidden app can't show panels
        return p
    }

    private func item(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target ?? self
        return i
    }
}
