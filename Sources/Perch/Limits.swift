import Foundation

/// One usage window on one plan, as the provider last reported it.
struct Limit: Identifiable, Equatable, Codable {
    let agent: Agent
    let account: String?
    /// Length of the window. Names come from this, because providers reorder their windows.
    let window: TimeInterval
    let used: Double
    let resetsAt: Date
    let observedAt: Date

    var id: String { "\(agent.rawValue)|\(account ?? "")|\(Int(window))" }

    var name: String {
        let plan = [agent.name, account].compactMap { $0 }.joined(separator: " ")
        switch window {
        case ..<86_400: return "\(plan) \(Int((window / 3600).rounded()))h"
        case 6.5 * 86_400 ..< 7.5 * 86_400: return "\(plan) week"
        case 27 * 86_400 ..< 32 * 86_400: return "\(plan) month"
        default: return "\(plan) \(Int((window / 86_400).rounded()))d"
        }
    }

    /// Codex: `primary` and `secondary` can each be any length, or missing.
    static func codex(_ raw: [String: Any], observedAt: Date) -> [Limit] {
        ["primary", "secondary"].compactMap { key in
            guard let window = raw[key] as? [String: Any],
                  let used = window["used_percent"] as? Double,
                  let minutes = window["window_minutes"] as? Double, minutes > 0,
                  let reset = window["resets_at"] as? Double else { return nil }
            return Limit(agent: .codex, account: nil, window: minutes * 60, used: used / 100,
                         resetsAt: Date(timeIntervalSince1970: reset), observedAt: observedAt)
        }
    }

    /// Claude Code's documented status line data. Either window can be missing.
    static func claude(_ status: [String: Any], account: String?, observedAt: Date) -> [Limit] {
        let limits = status["rate_limits"] as? [String: Any] ?? [:]
        return [("five_hour", 5 * 3600.0), ("seven_day", 7 * 86_400.0)].compactMap { key, length in
            guard let window = limits[key] as? [String: Any],
                  let used = window["used_percentage"] as? Double,
                  let reset = window["resets_at"] as? Double else { return nil }
            return Limit(agent: .claude, account: account, window: length, used: used / 100,
                         resetsAt: Date(timeIntervalSince1970: reset), observedAt: observedAt)
        }
    }

    /// Several sessions report the same plan, and an idle one can repeat an old figure.
    /// Usage only rises within a window, so the higher figure is the newer one.
    func merged(with other: Limit) -> Limit {
        if abs(resetsAt.timeIntervalSince(other.resetsAt)) > 60 { return resetsAt > other.resetsAt ? self : other }
        return other.used > used ? other : self
    }
}

/// A limit as a race: the car is at "now" and the flag is the reset.
struct RaceLane: Identifiable, Equatable {
    enum Outcome: Equatable {
        /// Out until the reset, full again, or simply counting down.
        case empty, wasReset, tooEarly
        case makesIt, runsDry(Date)
    }

    let limit: Limit
    let outcome: Outcome
    /// 0 is the start of the window, 1 is the reset.
    let car: Double
    let reach: Double
    let isStale: Bool

    var id: String { limit.id }
    /// After a reset the window is full again, whether or not the provider has said so yet.
    var left: Int { outcome == .wasReset ? 100 : max(0, Int((100 - 100 * limit.used + 0.000001).rounded(.down))) }

    init(_ limit: Limit, now: Date = Date()) {
        self.limit = limit
        isStale = now < limit.resetsAt && now.timeIntervalSince(limit.observedAt) > 10 * 60
        func place(_ date: Date) -> Double {
            min(1, max(0, 1 - limit.resetsAt.timeIntervalSince(date) / limit.window))
        }
        car = now >= limit.resetsAt ? 0 : place(now)
        if now >= limit.resetsAt {
            (outcome, reach) = (.wasReset, 1)
        } else if limit.used >= 1 {
            (outcome, reach) = (.empty, car)
        } else {
            // The pace was true when observed, so measure it from then.
            let elapsed = place(limit.observedAt)
            if elapsed < 0.1 || limit.used <= 0 {
                (outcome, reach) = (limit.used <= 0 ? .makesIt : .tooEarly, 1)
            } else if elapsed / limit.used >= 1 {
                (outcome, reach) = (.makesIt, 1)
            } else {
                let dry = limit.resetsAt.addingTimeInterval(-limit.window * (1 - elapsed / limit.used))
                // Past its forecast but not reported empty: it must have slowed down.
                (outcome, reach) = dry > now ? (.runsDry(dry), elapsed / limit.used) : (.tooEarly, 1)
            }
        }
    }

    private var urgency: Double {
        switch outcome {
        case .empty: 0
        case .runsDry: 1 + reach
        case .makesIt, .tooEarly: 3 - limit.used
        case .wasReset: 4
        }
    }

    /// An account nobody has used for a week is not shown.
    private static func isCurrent(_ limit: Limit, now: Date) -> Bool { now.timeIntervalSince(limit.observedAt) < 8 * 86_400 }

    /// Most at risk first.
    static func race(_ limits: [Limit], now: Date = Date()) -> [RaceLane] {
        return limits.filter { isCurrent($0, now: now) }
            .map { RaceLane($0, now: now) }
            .sorted { ($0.urgency, $0.id) < ($1.urgency, $1.id) }
    }

    /// The main agent's lanes first, then the rest by how soon they run out. When there is not
    /// room for all of them, every agent keeps its most urgent one.
    static func race(_ limits: [Limit], first main: Agent, count: Int, now: Date = Date()) -> [RaceLane] {
        let all = race(limits, now: now), mine = all.filter { $0.limit.agent == main }, others = all.filter { $0.limit.agent != main }
        guard mine.count + others.count > count else { return mine + others }
        var seen: Set<Agent> = []
        let first = others.filter { seen.insert($0.limit.agent).inserted }, rest = others.filter { !first.contains($0) }
        let kept = Set((mine.prefix(max(1, count - first.count)) + first + rest).prefix(count).map(\.id))
        return (mine + others).filter { kept.contains($0.id) }
    }
}
