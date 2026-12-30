import Foundation

/// Asks Codex itself for its limits. Its logs only mention them after some replies, and on
/// some plans never. Asking uses nothing up.
enum CodexLimits {
    static func find(home: String = NSHomeDirectory()) -> String? {
        AgentCommand.find("codex", home: home, also: ["/Applications/Codex.app/Contents/Resources"])
    }

    static func ask() -> LimitAsker.Answer { find().map(ask) ?? .absent }

    static func ask(_ codex: String) -> LimitAsker.Answer {
        let hello = #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"perch","title":"Perch","version":"1"}}}"#
        return AgentCommand.talk(to: codex, ["app-server"], saying: [hello]) { json, say in
            switch json["id"] as? Int {
            case 1: say(#"{"method":"initialized"}"#) && say(#"{"id":2,"method":"account/rateLimits/read"}"#) ? nil : .failed
            case 2: read(json)
            default: nil
            }
        } ?? .failed
    }

    static func read(_ reply: [String: Any], now: Date = Date()) -> LimitAsker.Answer {
        guard let result = reply["result"] as? [String: Any], let raw = result["rateLimits"] as? [String: Any] else { return .failed }
        let limits = ["primary", "secondary"].compactMap { key -> Limit? in
            guard let window = raw[key] as? [String: Any], let used = window["usedPercent"] as? Double,
                  let minutes = window["windowDurationMins"] as? Double, minutes > 0, let reset = window["resetsAt"] as? Double else { return nil }
            return Limit(agent: .codex, account: nil, window: minutes * 60, used: used / 100, resetsAt: Date(timeIntervalSince1970: reset), observedAt: now)
        }
        return limits.isEmpty ? .unlimited : .limits(limits)
    }
}
