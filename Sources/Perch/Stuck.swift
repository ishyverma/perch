import Foundation

/// Notices agents that are going nowhere.
struct StuckWatch {
    static let quiet: TimeInterval = 10 * 60
    private var announced: Set<String> = []

    /// What is wrong with each session, in a few words.
    static func find(in sessions: [Session], now: Date = Date()) -> [String: String] {
        var found: [String: String] = [:]
        for session in sessions where session.state == .working {
            if session.turn.isLooping {
                found[session.id] = "Failed \(session.turn.failures) times in a row"
            } else if let last = session.lastEventAt, now.timeIntervalSince(last) >= quiet,
                      // Its own log is silent while a subagent works.
                      session.activity.step != "Running a subagent" {
                found[session.id] = "Quiet for \(Int(now.timeIntervalSince(last) / 60)) min"
            }
        }
        return found
    }

    /// Sessions that have just got stuck. Each spell is announced once.
    mutating func news(in sessions: [Session], now: Date = Date()) -> [Session] {
        let found = Self.find(in: sessions, now: now)
        func key(_ session: Session) -> String {
            session.turn.isLooping ? "\(session.id) loop" : "\(session.id) \(session.lastEventAt?.timeIntervalSince1970 ?? 0)"
        }
        let stuck = sessions.filter { found[$0.id] != nil }
        announced.formIntersection(stuck.map(key))
        return stuck.filter { announced.insert(key($0)).inserted }
    }
}
