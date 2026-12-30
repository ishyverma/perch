import Foundation

/// Asks Codex itself for its limits. Its logs only mention them after some replies, and on
/// some plans never, so waiting for one could take forever. Codex answers with its own
/// sign-in, which Perch never sees, and asking uses nothing up.
@MainActor
final class CodexLimits {
    enum Answer: Equatable {
        case limits([Limit])
        /// Signed in, on a plan without limits.
        case unlimited
        /// Not signed in, offline, or a Codex too old to ask.
        case failed
        /// Its command is not on this Mac. Its app still logs them.
        case absent
    }

    private let onAnswer: (Answer) -> Void
    private var askedAt = Date.distantPast
    private(set) var isAsking = false
    init(onAnswer: @escaping (Answer) -> Void) { self.onAnswer = onAnswer }

    /// Asks again only once the last answer is older than `age`.
    func refresh(olderThan age: TimeInterval = 0) {
        guard !isAsking, Date().timeIntervalSince(askedAt) > age else { return }
        guard let codex = Self.find() else { return onAnswer(.absent) }
        (isAsking, askedAt) = (true, Date())
        DispatchQueue.global(qos: .utility).async {
            let answer = Self.ask(codex)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.isAsking = false
                    self?.onAnswer(answer)
                }
            }
        }
    }

    /// An app does not get the person's PATH, so look where Codex is usually installed.
    nonisolated static func find(home: String = NSHomeDirectory()) -> String? {
        let files = FileManager.default, nvm = "\(home)/.nvm/versions/node"
        let versions = ((try? files.contentsOfDirectory(atPath: nvm)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin",
                       "\(home)/Library/pnpm", "\(home)/.asdf/shims", "\(home)/.local/share/mise/shims"] + versions.map { "\(nvm)/\($0)/bin" }
            + ["/Applications/Codex.app/Contents/Resources"]
        return folders.map { "\($0)/codex" }.first(where: files.isExecutableFile)
    }

    nonisolated static func ask(_ codex: String) -> Answer {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: codex)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        // Installed with npm, it needs the node beside it.
        environment["PATH"] = [(codex as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":")
        process.environment = environment
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
        guard (try? process.run()) != nil else { return .failed }
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            process.terminate()
        }
        func send(_ text: String) -> Bool { (try? input.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))) != nil }
        guard send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"perch","title":"Perch","version":"1"}}}"#) else { return .failed }
        var pending = Data()
        while case let chunk = output.fileHandleForReading.availableData, !chunk.isEmpty {
            pending.append(chunk)
            while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(pending[..<end])
                pending = Data(pending[(end + 1)...])
                guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = json["id"] as? Int else { continue }
                if id == 1 { guard send(#"{"method":"initialized"}"#), send(#"{"id":2,"method":"account/rateLimits/read"}"#) else { return .failed } }
                if id == 2 { return read(json) }
            }
        }
        return .failed
    }

    nonisolated static func read(_ reply: [String: Any], now: Date = Date()) -> Answer {
        guard let result = reply["result"] as? [String: Any], let raw = result["rateLimits"] as? [String: Any] else { return .failed }
        let limits = ["primary", "secondary"].compactMap { key -> Limit? in
            guard let window = raw[key] as? [String: Any], let used = window["usedPercent"] as? Double,
                  let minutes = window["windowDurationMins"] as? Double, minutes > 0, let reset = window["resetsAt"] as? Double else { return nil }
            return Limit(agent: .codex, account: nil, window: minutes * 60, used: used / 100, resetsAt: Date(timeIntervalSince1970: reset), observedAt: now)
        }
        return limits.isEmpty ? .unlimited : .limits(limits)
    }
}
