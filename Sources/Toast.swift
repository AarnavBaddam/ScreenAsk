import AppKit
import SwiftUI

/// ScreenAsk's own notification. macOS banners always sit top right for about 5 seconds and apps can't change that,
/// so this one is drawn by ScreenAsk: any of 9 spots on the screen under the mouse, for a chosen time.
/// It ignores clicks, so a centered one never blocks what's under it, and screen capture excludes it.
@MainActor
enum Toast {
    enum Position: String, CaseIterable, Identifiable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight, system
        var id: String { rawValue }
        var label: String {
            switch self {
            case .topLeft: "Top Left"
            case .top: "Top Center"
            case .topRight: "Top Right"
            case .left: "Left"
            case .center: "Center"
            case .right: "Right"
            case .bottomLeft: "Bottom Left"
            case .bottom: "Bottom Center"
            case .bottomRight: "Bottom Right"
            case .system: "macOS Notification Center"
            }
        }
    }

    private static var panel: NSPanel?
    private static var hide: Task<Void, Never>?
    private static var queue: [String] = []

    /// Shows answers one after another, each for its full time, so none is missed.
    static func enqueue(_ text: String) {
        queue.append(text)
        if panel == nil { showNext() }
    }

    static func clear() {
        queue = []
        hide?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    private static func showNext() {
        guard !queue.isEmpty else { return }
        show(queue.removeFirst())
    }

    /// Shows `text` now, replacing whatever is up (Settings' Preview uses this directly).
    static func show(_ text: String, at position: Position = Settings.toastPosition,
                     for seconds: Double = Settings.toastSeconds)
    {
        guard let screen = NSScreen.underMouse else { return }  // no display connected
        panel?.orderOut(nil)
        let view = NSHostingView(rootView: ToastView(text: text))
        let size = view.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.ignoresMouseEvents = true
        p.contentView = view
        p.setFrameOrigin(origin(position, size: size, in: screen.visibleFrame))
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        NSSound(named: "Tink")?.play()
        panel = p

        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }, completionHandler: nil)
            try? await Task.sleep(for: .seconds(0.3))
            guard !Task.isCancelled else { return }
            p.orderOut(nil)
            panel = nil
            showNext()
        }
    }

    /// Bottom-left corner of a toast of `size` at `position` in `frame`, 16 points in from the edges.
    nonisolated static func origin(_ position: Position, size: CGSize, in f: CGRect) -> CGPoint {
        let i = Position.allCases.firstIndex(of: position)!
        let (col, row) = (i % 3, i / 3)  // row 0 = top; .system never gets here
        let m: CGFloat = 16
        let x = [f.minX + m, f.midX - size.width / 2, f.maxX - size.width - m][col]
        let y = [f.maxY - size.height - m, f.midY - size.height / 2, f.minY + m][min(row, 2)]
        return CGPoint(x: x, y: y)
    }

    nonisolated static func selfTest() {
        let f = CGRect(x: 0, y: 0, width: 1000, height: 800), s = CGSize(width: 100, height: 50)
        precondition(origin(.topRight, size: s, in: f) == CGPoint(x: 884, y: 734))
        precondition(origin(.center, size: s, in: f) == CGPoint(x: 450, y: 375))
        precondition(origin(.bottomLeft, size: s, in: f) == CGPoint(x: 16, y: 16))
        precondition(origin(.left, size: s, in: f) == CGPoint(x: 16, y: 375))
    }
}

extension NSScreen {
    /// nil only while no display is connected.
    static var underMouse: NSScreen? { screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main ?? screens.first }
}

private struct ToastView: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(Branding.name).font(.headline)
                Text(text).font(.system(size: 13)).lineLimit(6).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.white.opacity(0.12)))
    }
}
