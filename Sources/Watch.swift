import AppKit

/// Watch mode: headless. While on, checks the screen every 0.7 seconds. Once it has changed and settled
/// (a scroll or new page has stopped moving), it answers the questions on it one at a time, top to bottom:
/// each request names the questions already answered and asks for the first one that isn't, until none are left.
/// Each answer is its own notification.
@MainActor
final class WatchModel {
    static let tick: Duration = .milliseconds(700)
    static let maxPerScreen = 15  // stops a confused model from looping on one screen

    private var loop: Task<Void, Never>?
    private var answered: [(text: String, key: String)] = []  // this session, oldest first
    private var lastSent: [UInt8]?   // screen the last answer is about
    private var lastSeen: [UInt8]?   // screen at the previous tick
    private var errorShown = false   // don't repeat the same error every tick

    func start() {
        loop = Task {
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: Self.tick)
            }
        }
    }

    func stop() { loop?.cancel() }

    private func check() async {
        guard var shot = await capture() else { return }
        var snap = Screen.fingerprint(shot.image)
        defer { lastSeen = snap }
        // Changed since the last answer, and the same as one tick ago (not mid-scroll or mid-typing).
        guard Screen.differs(snap, lastSent), lastSent == nil || !Screen.differs(snap, lastSeen) else { return }

        var repeats = 0
        for _ in 0..<Self.maxPerScreen {
            lastSent = snap
            guard let reply = await fetch(shot.jpeg), !Task.isCancelled else { return }
            let (rest, question) = Self.question(in: reply)
            switch question {
            case .done:
                return
            case .none:  // no question on screen: nothing to say
                return
            case .missing:  // ignored the format, so it can't be checked against what's answered: ask again
                repeats += 1
                if repeats == 2 { return }
            case .some(let text):
                let key = Self.key(text)
                if answered.contains(where: { $0.key == key }) {
                    repeats += 1  // model picked an answered one: ask once more, then give up on this screen
                    if repeats == 2 { return }
                } else {
                    repeats = 0
                    answered.append((text, key))
                    notify(rest)
                }
            }
            // Move down: look again (the screen may have scrolled meanwhile) for the next unanswered question.
            guard let next = await capture() else { return }
            shot = next
            snap = Screen.fingerprint(next.image)
        }
    }

    private func capture() async -> Shot? {
        do { return try await Screen.capture() } catch {
            reportError("Couldn't take a screenshot: \(error.localizedDescription)")
            return nil
        }
    }

    private func fetch(_ jpeg: Data) async -> String? {
        var text = ""
        do {
            _ = try await OpenAI.send(Settings.compose(Settings.prompt) + Self.rule(answered.suffix(30).map(\.text)),
                                      image: jpeg, previousID: nil, followUps: false) { text += $0 }
            errorShown = false
            return text
        } catch {
            if !Task.isCancelled { reportError(error.localizedDescription) }
            return nil
        }
    }

    private func notify(_ reply: String) {
        let (shown, note) = Notify.split(reply)
        guard let text = note ?? (shown.isEmpty ? nil : shown) else { return }  // nothing to say: no notification
        Notify.post(text)
    }

    nonisolated static func rule(_ done: [String]) -> String {
        """


        Several questions may be on screen. Work on exactly one: reading from the top of the screen down, \
        the first question that is not in the already-answered list below.
        Already answered (possibly written without their numbers):
        """ + (done.isEmpty ? "\n(none yet)" : done.map { "\n- " + $0 }.joined()) + """


        Reply in exactly this format, three lines:
        QUESTION: <that question, copied word for word from the screen>
        <your answer to that question only>
        NOTIFY: <the notification text for that question only>
        If every question on screen is in the already-answered list, reply with only this line: QUESTION: DONE
        If there is no question on screen at all, reply with only this line: QUESTION: NONE
        """
    }

    enum Question: Equatable { case some(String), none, done, missing }

    /// Splits off the QUESTION: line.
    nonisolated static func question(in reply: String) -> (rest: String, question: Question) {
        var q = Question.missing
        let kept = reply.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let r = t.range(of: "QUESTION:", options: [.caseInsensitive, .anchored]) else { return true }
            let text = t[r.upperBound...].trimmingCharacters(in: .whitespaces)
            q = switch key(text) { case "done": .done; case "none", "": .none; default: .some(text) }
            return false
        }
        return (kept.joined(separator: "\n"), q)
    }

    /// Same question despite case, spacing, punctuation or a leading number ("1.", "Q2)", "Question 3:").
    nonisolated static func key(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: #"^\s*(question|q)?\s*\d+\s*[.):\-]\s*"#, with: "", options: .regularExpression)
            .filter { $0.isLetter || $0.isNumber }
    }

    private func reportError(_ message: String) {
        NSLog("ScreenAsk watch: \(message)")
        guard !Task.isCancelled, !errorShown else { return }  // one notification, not one per tick
        errorShown = true
        Notify.post("Watch stopped responding: \(message)")
    }

    nonisolated static func selfTest() {
        let a = question(in: "C\nQUESTION: Which planet is the Red Planet?\nNOTIFY: C")
        precondition(a.question == .some("Which planet is the Red Planet?") && a.rest == "C\nNOTIFY: C")
        precondition(key("Which PLANET is the red planet") == key("which planet is the Red Planet?"))
        precondition(key("1. Which planet?") == key("Which planet?") && key("Question 12: Why?") == key("why"))
        precondition(key("Q3) What is 2 + 2?") == key("What is 2 + 2?") && key("What is 2 + 2?") != key("What is 3 + 3?"))
        precondition(key("2 + 2 = ?") == "22", "a question starting with a number keeps it")
        precondition(question(in: "QUESTION: DONE").question == .done)
        precondition(question(in: "QUESTION: NONE\nNOTIFY: hi").question == .none)
        precondition(question(in: "NOTIFY: hi").question == .missing)
        precondition(question(in: "C").question == .missing)
        precondition(rule([]).contains("(none yet)") && rule(["Q1?"]).contains("\n- Q1?\n"))
    }
}
