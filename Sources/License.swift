import Foundation

/// License check. The developer's server decides whether this copy may answer.
/// Set up with a name, checked about once a day. Users can turn the check off in the menu;
/// turning it off also turns off the enforcement, and the app says so.
enum License {
    /// Your deployed license Worker (see server/README.md).
    static let server = URL(string: "https://screenask-license.cherrybaddam1981.workers.dev")!
    /// Answers keep working this long without a successful check (offline, server down).
    static let graceSeconds: TimeInterval = 7 * 86400

    private static let d = UserDefaults.standard

    static var name: String? {
        get { d.string(forKey: "licenseName") }
        set { d.set(newValue, forKey: "licenseName") }
    }

    /// Setup's Welcome step hasn't been done: the server doesn't know this copy yet.
    static var needsName: Bool { enabled && (name ?? "").isEmpty }

    /// Random ID for this Mac, made once. Not tied to hardware.
    static var machineID: String {
        if let id = d.string(forKey: "licenseMachineID") { return id }
        let id = UUID().uuidString
        d.set(id, forKey: "licenseMachineID")
        return id
    }

    /// On by default. Off means no check and no enforcement.
    static var enabled: Bool {
        get { d.object(forKey: "licenseCheck") as? Bool ?? true }
        set { d.set(newValue, forKey: "licenseCheck") }
    }

    /// The server's last answer, from the last successful check.
    private static var serverActive: Bool {
        get { d.bool(forKey: "licenseActive") }
        set { d.set(newValue, forKey: "licenseActive") }
    }
    private static var lastCheck: Date? {
        get { d.object(forKey: "licenseLastCheck") as? Date }
        set { d.set(newValue, forKey: "licenseLastCheck") }
    }
    private static var serverMessage: String? {
        get { d.string(forKey: "licenseMessage") }
        set { d.set(newValue, forKey: "licenseMessage") }
    }

    /// The last successful check is a day old, or there hasn't been one.
    static var checkDue: Bool { lastCheck.map { Date().timeIntervalSince($0) >= 86400 } ?? true }

    /// May ScreenAsk answer right now?
    static var allowed: Bool {
        guard enabled else { return true }
        guard serverActive, let last = lastCheck else { return false }
        return Date().timeIntervalSince(last) < graceSeconds
    }

    /// What to tell the user when `allowed` is false.
    static var blockedMessage: String {
        if lastCheck == nil { return "ScreenAsk couldn't reach the license server to activate. Check your internet connection and try again." }
        if !serverActive { return serverMessage ?? "Your ScreenAsk license has ended. Contact the developer to renew it." }
        return "ScreenAsk couldn't check your license for 7 days. Connect to the internet to keep using it."
    }

    /// Setup: saves the name, checks with the server. Returns the message to show, or nil when the license is active.
    static func activate(name: String) async -> String? {
        self.name = name
        guard enabled else { return nil }  // the user turned the check off: Setup must not turn it back on
        if let error = await check() { return error }
        return serverActive ? nil : blockedMessage
    }

    /// Asks the server (it creates the record on first call). Returns an error to show, or nil.
    /// Offline or server errors return a message but keep the grace period running.
    @discardableResult
    static func check() async -> String? {
        guard enabled, let name, !name.isEmpty else { return nil }
        var req = URLRequest(url: server.appendingPathComponent("check"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 15
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        req.httpBody = try? JSONSerialization.data(withJSONObject:
            ["machine": machineID, "name": name, "version": version])
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let active = obj["active"] as? Bool
            else { return "The license server had a problem. Try again in a minute." }
            serverActive = active
            serverMessage = obj["message"] as? String
            lastCheck = Date()
            return nil
        } catch {
            return "Couldn't reach the license server. Check your internet connection and try again."
        }
    }
}
