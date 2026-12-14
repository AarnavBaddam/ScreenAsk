import Foundation

/// codex-p: answers through the Codex CLI's ChatGPT sign-in instead of an API key.
/// Each turn runs `codex exec`; a follow-up resumes the same Codex thread, so the screenshot is sent once.
enum Codex {
    static let instructions = OpenAI.instructions + """
         Answer only from the attached screenshot. Do not run commands, read files or edit anything.
        """

    /// Speed: low reasoning, the fast tier, and none of Codex's agent tools (a screenshot question needs none).
    /// Measured: about 3s per answer, down from about 6s.
    static let fastArgs = ["-c", #"model_reasoning_effort="low""#, "-c", #"service_tier="fast""#]
        + ["plugins", "apps", "multi_agent", "shell_tool", "unified_exec", "skill_search", "browser_use",
           "computer_use", "image_generation", "hooks", "goals", "shell_snapshot", "tool_suggest", "view_image",
           "in_app_browser", "skill_mcp_dependency_install"]
        .flatMap { ["-c", "features.\($0)=false"] }  // not --disable: it fails on a Codex version that lacks any one of them

    /// Finds codex (and node): apps get a bare PATH. A login shell covers Homebrew, but skips ~/.zshrc, where nvm and
    /// npm folders are usually set up, so those are added at the end (newest node first).
    static let launcher = #"path+=(/opt/homebrew/bin /usr/local/bin ~/.local/bin ~/.npm-global/bin ~/.volta/bin ~/.bun/bin ~/.nvm/versions/node/*/bin(NnOn)); exec codex "$@""#

    /// Parses one JSONL line from `codex exec --json`. Error events are returned, not thrown:
    /// Codex also reports retries this way, so only a run that ends without an answer fails.
    static func parse(_ line: String) -> (event: OpenAI.Event?, error: String?) {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        else { return (nil, nil) }  // login-shell noise or a non-JSON line
        let item = obj["item"] as? [String: Any]
        switch obj["type"] as? String {
        case "thread.started":
            return ((obj["thread_id"] as? String).map(OpenAI.Event.id), nil)
        case "item.completed" where item?["type"] as? String == "agent_message":
            return ((item?["text"] as? String).map(OpenAI.Event.text), nil)
        case "error":
            return (nil, obj["message"] as? String ?? "Codex error")
        case "turn.failed":
            return (nil, (obj["error"] as? [String: Any])?["message"] as? String ?? "Codex failed.")
        default:
            return (nil, nil)
        }
    }

    /// Runs one Codex turn. `keep: false` (watch mode) leaves no session or screenshot on disk.
    static func ask(_ question: String, image: Data, threadID: String?, keep: Bool)
        -> AsyncThrowingStream<OpenAI.Event, Error>
    {
        AsyncThrowingStream { cont in
            let p = Process()
            let task = Task.detached {
                let fm = FileManager.default
                let dir = fm.temporaryDirectory.appendingPathComponent("screenask-codex", isDirectory: true)
                let name = UUID().uuidString
                let shot = dir.appendingPathComponent(name + ".jpg"), log = dir.appendingPathComponent(name + ".log")
                defer { try? fm.removeItem(at: shot); try? fm.removeItem(at: log) }
                do {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    fm.createFile(atPath: log.path, contents: nil)

                    var args = ["exec"]
                    if threadID != nil { args.append("resume") }
                    args += ["--json", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules"] + fastArgs
                    if !keep { args.append("--ephemeral") }
                    if let threadID {
                        args += [threadID, "-"]
                    } else {
                        try image.write(to: shot)
                        args += ["-s", "read-only", "-C", dir.path, "-i", shot.path, "-"]  // "-": prompt on stdin
                    }
                    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    p.arguments = ["-lc", launcher, "codex"] + args
                    let input = Pipe(), output = Pipe()
                    p.standardInput = input
                    p.standardOutput = output
                    p.standardError = try FileHandle(forWritingTo: log)
                    try Task.checkCancellation()
                    try p.run()
                    let prompt = threadID == nil ? instructions + "\n\n" + question : question
                    // If Codex has already quit, writing would kill ScreenAsk (SIGPIPE). The checks below say what went wrong.
                    let stdin = input.fileHandleForWriting
                    _ = fcntl(stdin.fileDescriptor, F_SETNOSIGPIPE, 1)
                    try? stdin.write(contentsOf: Data(prompt.utf8))
                    try? stdin.close()

                    var answered = false, lastError: String?
                    for try await line in output.fileHandleForReading.bytes.lines {
                        let (event, error) = parse(line)
                        if let error { lastError = error }
                        guard let event, event != .text("") else { continue }
                        if case .text(let t) = event {
                            cont.yield(.text(answered ? "\n\n" + t : t))
                            answered = true
                        } else {
                            cont.yield(event)
                        }
                    }
                    p.waitUntilExit()
                    try Task.checkCancellation()
                    if p.terminationStatus == 127 {
                        throw AppError("Codex CLI not found. Install it (npm i -g @openai/codex), then run codex login in Terminal.")
                    }
                    if !answered || p.terminationStatus != 0 {
                        let stderr = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                        let tail = stderr.split(separator: "\n")
                            .last { !$0.contains("rmcp") && !$0.hasPrefix("Reading prompt") }
                        throw AppError(lastError ?? tail.map(String.init)
                            ?? "Codex exited with status \(p.terminationStatus). Run codex login in Terminal.")
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in
                task.cancel()
                if p.isRunning { p.terminate() }  // exec'd, so this stops codex itself
            }
        }
    }

    /// Same contract as OpenAI.send: streams text to onText, returns the Codex thread id for follow-ups.
    @MainActor
    static func send(_ question: String, image: Data, previousID: String?, keep: Bool,
                     onText: (String) -> Void) async throws -> String?
    {
        var id: String?
        for try await event in ask(question, image: image, threadID: previousID, keep: keep) {
            switch event {
            case .id(let x): id = x
            case .text(let t): onText(t)
            }
        }
        try Task.checkCancellation()  // a cancelled stream just ends, which would look like a finished answer
        return id
    }

    /// Runs `codex <args>`. Returns the exit status; 127 = not found.
    static func runCLI(_ args: [String], as p: Process = Process()) async -> Int32 {
        await Task.detached { () -> Int32 in
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-lc", launcher, "codex"] + args
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return 127 }
            p.waitUntilExit()
            return p.terminationStatus
        }.value
    }

    static func isSignedIn() async -> Bool {
        await runCLI(["login", "status"]) == 0
    }

    static let cancelled = "Sign-in cancelled."
    @MainActor private(set) static var signingIn = false
    @MainActor private static var login: Process?

    /// `codex login` waits for the browser forever, so someone who closed that page needs a way out.
    @MainActor
    static func cancelSignIn() {
        if let login, login.isRunning { login.terminate() }
    }

    /// Runs `codex login`, which opens the browser for ChatGPT OAuth, and waits for it. Returns an error to show, or nil.
    @MainActor
    static func signIn() async -> String? {
        let p = Process()
        login = p
        defer { login = nil }
        let status = await runCLI(["login"], as: p)
        if status == 127 { return "Codex CLI not found. Install it (npm i -g @openai/codex), then try again." }
        if status == SIGTERM || status == 128 + SIGTERM { return cancelled }
        guard await isSignedIn() else { return "Sign-in didn't finish. Try Use Codex Sign-In again." }
        return nil
    }

    /// Turns codex-p on, signing in first if needed. Returns an error to show, or nil.
    @MainActor
    static func enable() async -> String? {
        guard !signingIn else { return cancelled }
        signingIn = true
        defer { signingIn = false }
        if !(await isSignedIn()), let problem = await signIn() { return problem }
        Settings.useCodex = true
        return nil
    }

    static func selfTest() {
        precondition(parse(#"{"type":"thread.started","thread_id":"t1"}"#).event == .id("t1"))
        precondition(parse(#"{"type":"item.completed","item":{"id":"i","type":"agent_message","text":"Hi"}}"#).event == .text("Hi"))
        precondition(parse(#"{"type":"item.completed","item":{"id":"i","type":"reasoning","text":"hmm"}}"#).event == nil)
        precondition(parse(#"{"type":"turn.failed","error":{"message":"not logged in"}}"#).error == "not logged in")
        precondition(parse(#"{"type":"error","message":"Reconnecting 1/5"}"#).error == "Reconnecting 1/5")
        precondition(parse("Last login: Mon").event == nil)
    }
}
