import Foundation

/// Estimates how much of a limit each session used.
///
/// Providers report one figure for the whole plan. Each time it rises, the rise is split
/// between the sessions that worked since the last report, by how much they did.
struct LimitShares {
    private var last: [String: Limit] = [:]
    /// What each session had spent when each limit last rose.
    private var marks: [String: [String: Double]] = [:]
    private var firstSeen: [String: Double] = [:]
    private var shares: [String: [String: Double]] = [:]

    mutating func note(_ sessions: [Session]) {
        for session in sessions where firstSeen[session.id] == nil { firstSeen[session.id] = session.spent }
        let live = Set(sessions.map(\.id))
        firstSeen = firstSeen.filter { live.contains($0.key) }
    }

    mutating func note(_ limits: [Limit], sessions: [Session]) {
        note(sessions)
        for limit in limits {
            let before = last[limit.id]
            guard before != limit else { continue }
            last[limit.id] = limit
            let isSameWindow = before.map { abs($0.resetsAt.timeIntervalSince(limit.resetsAt)) < 60 } ?? false
            if !isSameWindow { shares[limit.id] = [:] }
            let rise = isSameWindow ? limit.used - before!.used : 0
            let mine = sessions.filter { $0.agent == limit.agent && $0.account == limit.account }
            // Rounded reports can repeat a figure. What was spent meanwhile counts towards the next rise.
            guard rise > 0 || !isSameWindow else { continue }
            let work = mine.map { ($0.id, max(0, $0.spent - (marks[limit.id]?[$0.id] ?? firstSeen[$0.id] ?? $0.spent))) }
            let total = work.reduce(0) { $0 + $1.1 }
            if total > 0 { for (id, part) in work where part > 0 { shares[limit.id, default: [:]][id, default: 0] += rise * part / total } }
            marks[limit.id] = Dictionary(mine.map { ($0.id, $0.spent) }, uniquingKeysWith: { first, _ in first })
        }
    }

    /// The limit this session has used most of, if it is enough to mention.
    func biggest(for session: Session, now: Date = Date()) -> (share: Double, limit: Limit)? {
        shares.compactMap { id, parts -> (share: Double, limit: Limit)? in
            guard let part = parts[session.id], part >= 0.03, let limit = last[id], limit.resetsAt > now else { return nil }
            return (part, limit)
        }.max { ($0.share, $1.limit.id) < ($1.share, $0.limit.id) }
    }
}
