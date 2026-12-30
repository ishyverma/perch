import Foundation

/// Asks Claude Code for the figures behind its /usage page. Its status line has them too, but
/// only in a terminal, and only after a reply. No prompt is sent, so nothing is used up.
///
/// The question is one Claude Code's own SDK asks. It is not documented, so if it ever
/// changes, the status line still reports.
enum ClaudeLimits {
    /// Every account that is connected. One that does not answer does not hide the others.
    static func ask() -> LimitAsker.Answer {
        guard let claude = AgentCommand.find("claude") else { return .absent }
        let folders = ClaudeSetup.connectedFolders
        guard !folders.isEmpty else { return .absent }
        let answers = folders.map { ask(claude, account: $0) }
        let limits = answers.flatMap { if case .limits(let found) = $0 { found } else { [Limit]() } }
        return !limits.isEmpty ? .limits(limits) : answers.contains(.failed) ? .failed : .unlimited
    }

    static func ask(_ claude: String, account folder: URL) -> LimitAsker.Answer {
        // Without the person's settings, so none of their hooks or servers start for this.
        let arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config"]
        let account = ClaudeSource.account(of: folder)
        // Naming the usual folder makes Claude look for a different sign-in.
        let environment = account == nil ? [:] : ["CLAUDE_CONFIG_DIR": folder.path]
        let questions = ["initialize", "get_usage"].map { #"{"type":"control_request","request_id":"\#($0)","request":{"subtype":"\#($0)"}}"# }
        return AgentCommand.talk(to: claude, arguments, environment: environment, saying: questions) { json, _ in
            guard json["type"] as? String == "control_response", let reply = json["response"] as? [String: Any],
                  reply["request_id"] as? String == "get_usage" else { return nil }
            return read(reply["response"] as? [String: Any] ?? [:], account: account)
        } ?? .failed
    }

    static func read(_ usage: [String: Any], account: String?, now: Date = Date()) -> LimitAsker.Answer {
        guard let isAvailable = usage["rate_limits_available"] as? Bool else { return .failed }
        guard isAvailable else { return .unlimited }
        // Missing when it is signed in but could not reach its server.
        guard let raw = usage["rate_limits"] as? [String: Any] else { return .failed }
        let limits = [("five_hour", 5 * 3600.0), ("seven_day", 7 * 86_400.0)].compactMap { key, length -> Limit? in
            guard let window = raw[key] as? [String: Any], let used = window["utilization"] as? Double,
                  let reset = LogTime.moment(window["resets_at"]) else { return nil }
            return Limit(agent: .claude, account: account, window: length, used: used / 100, resetsAt: reset, observedAt: now)
        }
        return limits.isEmpty ? .unlimited : .limits(limits)
    }
}
