import Foundation

/// Asks Antigravity's command for its quota. Its status line only reports while it is open.
enum AntigravityLimits {
    static func ask() -> LimitAsker.Answer {
        guard let agy = AgentCommand.find("agy") else { return .absent }
        return ask(agy)
    }

    static func ask(_ agy: String) -> LimitAsker.Answer {
        AgentCommand.talk(to: agy, ["usage", "--json"]) { json, _ in read(json) } ?? .failed
    }

    /// The same quotas its status line reports, by the same names, in another shape.
    static func read(_ reply: [String: Any], now: Date = Date()) -> LimitAsker.Answer {
        guard let command = reply["command"] as? [String: Any], let data = command["data"] as? [String: Any],
              let groups = data["groups"] as? [[String: Any]] else { return .failed }
        let buckets = groups.flatMap { $0["buckets"] as? [[String: Any]] ?? [] }
        let quota = Dictionary(buckets.compactMap { bucket in (bucket["id"] as? String).map { ($0, bucket) } }, uniquingKeysWith: { first, _ in first })
        let limits = Limit.antigravity(["quota": quota], observedAt: now)
        return limits.isEmpty ? .unlimited : .limits(limits)
    }
}
