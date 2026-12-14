import Foundation

/// What Antigravity's command says about itself through its status line: what each chat is
/// doing, and how much of each quota is left. Read-only. State is confined to `queue`.
final class AntigravitySource: @unchecked Sendable {
    struct Report: Equatable {
        let state: SessionState
        let folder: String?
        let model: String?
        let tokens: Int?
    }

    private let queue = DispatchQueue(label: "perch.antigravity", qos: .utility)
    private let folder: URL
    private let onChange: ([Report], [Limit]) -> Void
    private var watcher: DispatchSourceFileSystemObject?
    private var chats: [String: Report] = [:]

    init(folder: URL = ClaudeSetup.antigravityFolder, onChange: @escaping ([Report], [Limit]) -> Void) {
        (self.folder, self.onChange) = (folder, onChange)
    }

    /// Safe to call again, such as after connecting.
    func start() {
        queue.async { [self] in
            guard watcher == nil else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = open(folder.path, O_EVTONLY)
            guard file >= 0 else { return }
            // Each report replaces the last one, which changes the folder.
            let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: .write, queue: queue)
            watcher.setEventHandler { [weak self] in self?.read() }
            watcher.setCancelHandler { close(file) }
            watcher.resume()
            self.watcher = watcher
            read()
        }
    }

    private func read() {
        let file = folder.appendingPathComponent("status.json")
        guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let date = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date else { return }
        if let id = json["conversation_id"] as? String ?? json["session_id"] as? String { chats[id] = Self.report(json) }
        if chats.count > 50 { chats = [:] }
        let reports = Array(chats.values), limits = Limit.antigravity(json, observedAt: date)
        DispatchQueue.main.async { self.onChange(reports, limits) }
    }

    static func report(_ json: [String: Any]) -> Report {
        let state: SessionState = if json["tool_confirmation_pending"] as? Bool == true { .needsYou } else {
            switch json["agent_state"] as? String {
            case "idle", "error": .idle
            case nil: .running
            default: .working
            }
        }
        return Report(state: state, folder: json["cwd"] as? String, model: (json["model"] as? [String: Any])?["display_name"] as? String,
                      tokens: (json["context_window"] as? [String: Any])?["total_input_tokens"] as? Int)
    }

    /// The agent's own word replaces what was worked out from its files.
    static func fill(_ sessions: [Session], from reports: [Report]) -> [Session] {
        sessions.map { session in
            guard session.agent == .antigravity, let folder = session.folder else { return session }
            let matches = reports.filter { $0.folder == folder }
            // Chats that ended are still listed, and two in one folder cannot be told apart.
            guard matches.count == 1, let report = matches.first else { return session }
            var session = session
            (session.state, session.isGuess) = (report.state, false)
            (session.activity.model, session.activity.contextTokens) = (report.model, report.tokens)
            return session
        }
    }
}

extension Limit {
    /// `quota` maps names such as "gemini-weekly" to what is left. Only that one is documented,
    /// so the length of any other is read from its name, then from its reset.
    static func antigravity(_ status: [String: Any], observedAt: Date) -> [Limit] {
        let quota = status["quota"] as? [String: Any] ?? [:]
        return quota.sorted { $0.key < $1.key }.compactMap { name, value in
            guard let bucket = value as? [String: Any], bucket["disabled"] as? Bool != true,
                  let left = bucket["remaining_fraction"] as? Double else { return nil }
            let seconds = bucket["reset_in_seconds"] as? Double
            let reset = (bucket["reset_time"] as? String).flatMap { try? Date($0, strategy: .iso8601) } ?? seconds.map(observedAt.addingTimeInterval)
            guard let reset else { return nil }
            var words = name.lowercased().split { $0 == "-" || $0 == "_" }.map(String.init)
            let week: Set = ["weekly", "week", "7d"], short: Set = ["5h", "five", "hour", "hourly", "5", "hours"]
            let isWeek = words.contains(where: week.contains), isShort = words.contains(where: short.contains)
            words.removeAll { week.contains($0) || short.contains($0) }
            let wait = reset.timeIntervalSince(observedAt)
            let window: TimeInterval = isWeek ? 7 * 86_400 : isShort || wait <= 5 * 3600 ? 5 * 3600 : wait <= 86_400 ? 86_400 : 7 * 86_400
            return Limit(agent: .antigravity, account: words.isEmpty ? nil : words.joined(separator: " ").capitalized, window: window,
                         used: min(1, max(0, 1 - left)), resetsAt: reset, observedAt: observedAt)
        }
    }
}
