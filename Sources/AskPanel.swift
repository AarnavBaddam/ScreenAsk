import AppKit
import SwiftUI

/// Spotlight-style panel: takes keyboard input without pulling focus away from the app you were in.
final class AskPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct Turn: Identifiable {
    let id = UUID()
    let question: String
    var answer = ""
    var error: String?
}

@MainActor
final class AskModel: ObservableObject {
    let image: Data
    let thumbnail: NSImage?
    @Published var question = ""
    @Published var turns: [Turn] = []
    @Published var busy = false
    private var lastID: String?
    private var task: Task<Void, Never>?

    init(image: Data) {
        self.image = image
        thumbnail = NSImage(data: image)
    }

    func send() {
        guard !busy else { return }
        let typed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = typed.isEmpty ? "What's on my screen? Point out anything notable." : typed
        question = ""
        turns.append(Turn(question: q))
        let index = turns.count - 1
        busy = true
        task = Task {
            do {
                let id = try await OpenAI.send(Settings.compose(q), image: image, previousID: lastID) { turns[index].answer += $0 }
                lastID = id ?? lastID
                let (shown, note) = Notify.split(turns[index].answer)
                turns[index].answer = shown.isEmpty ? (note ?? "") : shown  // a NOTIFY-only reply would leave the placeholder up
                guard !turns[index].answer.isEmpty else { throw AppError("No answer came back. Try asking again.") }
                Notify.post(note ?? "Answer ready")
            } catch {
                if !Task.isCancelled { turns[index].error = error.localizedDescription }
            }
            busy = false
        }
    }

    func cancel() { task?.cancel() }
}

struct AskView: View {
    @ObservedObject var model: AskModel
    var close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if let thumb = model.thumbnail {
                    Image(nsImage: thumb)
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                        .help("This screenshot is sent with your first question")
                }
                TextField(model.turns.isEmpty ? "Ask about your screen, or press Return" : "Ask a follow-up",
                          text: $model.question)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($focused)
                    .onSubmit(model.send)
                if model.busy { ProgressView().controlSize(.small) }
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.system(size: 16)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
            }
            if !model.turns.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(model.turns) { turn in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(turn.question).font(.headline).foregroundStyle(.secondary)
                                    if let err = turn.error {
                                        Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                                    } else if turn.answer.isEmpty {
                                        Text("Looking at your screen…").foregroundStyle(.secondary)
                                    } else {
                                        Text(markdown(turn.answer)).textSelection(.enabled)
                                            // Answers can echo text from the screen: open only web links.
                                            .environment(\.openURL, OpenURLAction { url in
                                                ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
                                            })
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(turn.id)
                            }
                        }
                        .font(.system(size: 14))
                    }
                    .frame(minHeight: 60, maxHeight: 440)
                    .onChange(of: model.turns.last?.answer) {
                        if let id = model.turns.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
                HStack {
                    Text("Return to send · Esc to close").font(.caption).foregroundStyle(.tertiary)
                    Spacer()
                    Button("Copy Answer") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.turns.last?.answer ?? "", forType: .string)
                    }
                    .disabled(model.turns.last?.answer.isEmpty ?? true)
                }
            }
        }
        .padding(16)
        .frame(width: 640)
        .onAppear { focused = true }
    }
}

func markdown(_ s: String) -> AttributedString {
    (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(s)
}
