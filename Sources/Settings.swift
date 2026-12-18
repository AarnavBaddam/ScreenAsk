import SwiftUI

/// Prompts that persist across launches: the standing prompt sent with each screenshot,
/// and what the model should write in the notification.
enum Settings {
    private static let d = UserDefaults.standard
    static let defaultPrompt = "Help with whatever is on my screen. Be brief."

    static var prompt: String {
        get { (d.string(forKey: "watchPrompt")?.isEmpty == false) ? d.string(forKey: "watchPrompt")! : defaultPrompt }
        set { d.set(newValue, forKey: "watchPrompt") }
    }

    static var notifyInstruction: String {
        get { d.string(forKey: "notifyInstruction") ?? "" }
        set { d.set(newValue, forKey: "notifyInstruction") }
    }

    /// Where answers pop up. Default: ScreenAsk's own notification, top right.
    static var toastPosition: Toast.Position {
        get { d.string(forKey: "toastPosition").flatMap(Toast.Position.init) ?? .topRight }
        set { d.set(newValue.rawValue, forKey: "toastPosition") }
    }

    /// Seconds a notification stays up. 4.5 by default: a little shorter than a macOS banner (about 5).
    static var toastSeconds: Double {
        get { d.object(forKey: "toastSeconds") as? Double ?? 4.5 }
        set { d.set(newValue, forKey: "toastSeconds") }
    }

    /// How solid the notification text is, 0.1 (faint) to 1 (solid). 0.5 by default so it stays discreet.
    static var toastOpacity: Double {
        get { min(1, max(0.1, d.object(forKey: "toastOpacity") as? Double ?? 0.5)) }
        set { d.set(newValue, forKey: "toastOpacity") }
    }

    /// codex-p: answer through the Codex CLI's ChatGPT sign-in instead of an OpenAI API key.
    static var useCodex: Bool {
        get { d.bool(forKey: "useCodex") }
        set { d.set(newValue, forKey: "useCodex") }
    }

    /// Merges the notification instruction onto a prompt so the model emits a matching NOTIFY: line.
    static func compose(_ base: String) -> String {
        let note = notifyInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return base }
        return base + """


            End your reply with one line that starts with NOTIFY: and gives what this instruction asks for. \
            Never repeat the instruction itself.
            Instruction: \(note)
            """
    }
}

struct SettingsView: View {
    var close: () -> Void
    @State private var prompt = Settings.prompt
    @State private var notify = Settings.notifyInstruction
    @State private var position = Settings.toastPosition
    @State private var seconds = Settings.toastSeconds
    @State private var opacity = Settings.toastOpacity

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Settings").font(.title2.bold())

            field("Standing prompt",
                  "Sent to ChatGPT with every screenshot while watching. Change it here for all screens, or edit it inline while watching for just that session.",
                  text: $prompt, height: 90)

            field("Notification",
                  "What ChatGPT should write in the notification each time a response is done. Leave empty to get the answer itself.",
                  text: $notify, height: 70)

            VStack(alignment: .leading, spacing: 8) {
                Text("Where notifications appear").font(.headline)
                HStack {
                    Picker("Position", selection: $position) {
                        ForEach(Toast.Position.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Button("Preview") {
                        Toast.show("This is where answers will appear.", at: position, for: seconds, opacity: opacity)
                    }
                    .disabled(position == .system)
                }
                Stepper("Stays on screen for \(seconds.formatted(.number.precision(.fractionLength(1)))) seconds",
                        value: $seconds, in: 1...15, step: 0.5)
                    .disabled(position == .system)
                HStack {
                    Text("Text opacity")
                    Slider(value: $opacity, in: 0.1...1, step: 0.05) { editing in
                        // Show the new faintness when the slider is let go.
                        if !editing { Toast.show("This is how faint answers will look.", at: position, for: seconds, opacity: opacity) }
                    }
                    Text("\(Int((opacity * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                .disabled(position == .system)
                Text(position == .system
                     ? "Uses macOS banners: always top right, about 5 seconds, listed in Notification Center."
                     : "Shown on the screen your mouse is on. Clicks pass through it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button("Reset Prompt") { prompt = Settings.defaultPrompt }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") {
                    Settings.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? Settings.defaultPrompt : prompt
                    Settings.notifyInstruction = notify
                    Settings.toastPosition = position
                    Settings.toastSeconds = seconds
                    Settings.toastOpacity = opacity
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func field(_ title: String, _ hint: String, text: Binding<String>, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: text)
                .font(.system(size: 13))
                .frame(height: height)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.separator))
        }
    }
}
