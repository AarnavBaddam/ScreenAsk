import AppKit
import ServiceManagement
import SwiftUI

@main @MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { OpenAI.selfTest(); CapsAsk.selfTest(); return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)  // menu bar only, no Dock icon
        withExtendedLifetime(delegate) { app.run() }
    }

    private var statusItem: NSStatusItem!
    private var watchItem: NSMenuItem!
    private var hotKey: HotKey!
    private var watchTap: RightModifierTap!
    private var optionTap: RightModifierTap!
    private var capsTap: CapsLockTap!
    private let capsAsk = CapsAsk()
    private var onboarding: NSWindow?
    private var settingsWindow: NSWindow?
    private var panel: AskPanel?
    private var askModel: AskModel?
    private var watchModel: WatchModel?

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "ScreenAsk")

        hotKey = HotKey { [weak self] in self?.ask() }
        watchTap = RightModifierTap(.command) { [weak self] in self?.toggleWatch() }
        optionTap = RightModifierTap(.option) { [weak self] in self?.capsAsk.run() }  // same as double-tap ⇪
        capsTap = CapsLockTap { [weak self] in self?.capsAsk.run() }
        Notify.request()

        let menu = NSMenu()
        menu.addItem(item("Ask About My Screen  \(HotKey.label)", #selector(ask)))
        watchItem = item("Start Watching  \(RightModifierTap.Key.command.label)", #selector(toggleWatch))
        menu.addItem(watchItem)
        menu.addItem(item("Blink Answer on Caps LED  \(CapsLockTap.label) or \(RightModifierTap.Key.option.label)", #selector(capsAnswer)))
        menu.addItem(item("Test Notification", #selector(testNotification)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(showSettings), key: ",", target: nil))
        menu.addItem(item("API Keys…", #selector(showKeys)))
        menu.addItem(item("Use Codex Sign-In (codex-p)", #selector(toggleCodex)))
        menu.addItem(item("Setup…", #selector(showSetup)))
        menu.addItem(.separator())
        menu.addItem(item("Quit ScreenAsk", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        statusItem.menu = menu

        if !UserDefaults.standard.bool(forKey: "onboarded") || !Keychain.hasKey || !Screen.allowed
            || Install.runningFromDiskImage
        {
            showOnboarding()
        }
    }

    /// Opening the app again from Finder or Spotlight shows Setup instead of doing nothing.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showOnboarding()
        return false
    }

    // MARK: hotkey

    @objc func ask() {
        if let panel, panel.isVisible { panel.close(); return }  // hotkey toggles
        guard Keychain.hasKey, Screen.allowed else { showOnboarding(); return }
        Task {
            let shot: Shot
            do { shot = try await Screen.capture() } catch {
                NSAlert(error: error).runModal()
                return
            }
            let model = AskModel(image: shot.jpeg)
            let p = makePanel(AskView(model: model) { [weak self] in self?.panel?.close() })
            // Upper third of the screen under the mouse, like Spotlight.
            let f = mouseScreen().visibleFrame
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
        guard Keychain.hasKey, Screen.allowed else { showOnboarding(); return }
        let model = WatchModel()  // headless: no window, just notifications
        model.start()
        watchModel = model
        setWatching(true)  // the red eye says it's on; the first notification is an answer
    }

    private func setWatching(_ on: Bool) {
        watchItem.title = "\(on ? "Stop" : "Start") Watching  \(RightModifierTap.Key.command.label)"
        statusItem.button?.image = NSImage(systemSymbolName: on ? "eye.fill" : "eye",
                                           accessibilityDescription: on ? "ScreenAsk is watching" : "ScreenAsk")
        statusItem.button?.contentTintColor = on ? .systemRed : nil
    }

    // MARK: setup

    @objc func capsAnswer() { capsAsk.run() }

    @objc func testNotification() { Notify.test() }

    @objc func showSetup() { showOnboarding() }
    @objc func showKeys() { showOnboarding(step: 1) }

    @objc func toggleCodex() {
        Settings.useCodex.toggle()
        if !Keychain.hasKey { showOnboarding(step: 1) }  // switched off with no key saved
    }

    /// Keeps the codex-p checkmark current, however it was last changed (menu or Setup).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleCodex) { menuItem.state = Settings.useCodex ? .on : .off }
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

    private func mouseScreen() -> NSScreen {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
    }

    private func item(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = target ?? self
        return i
    }
}
