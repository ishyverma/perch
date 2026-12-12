import Foundation

/// Two running agents that edited the same file within a few minutes.
struct Collision: Identifiable, Equatable {
    let path: String
    let first: Session
    let second: Session
    let at: Date

    var id: String { "\(path)|\(min(first.id, second.id))|\(max(first.id, second.id))" }
    var file: String { (path as NSString).lastPathComponent }

    /// "Claude and Codex", or project names when both are the same agent.
    var who: String {
        if first.agent != second.agent { return "\(first.agent.name) and \(second.agent.name)" }
        if first.project != second.project { return "\(first.project) and \(second.project)" }
        return "Two \(first.agent.name) sessions"
    }

    /// Only agents still at work count: editing a file after another agent
    /// finished with it is normal.
    static func find(in sessions: [Session], now: Date = Date()) -> [Collision] {
        let active = sessions.filter { $0.state != .idle && $0.state != .open }.sorted { $0.id < $1.id }
        var found: [Collision] = []
        for (index, a) in active.enumerated() {
            for b in active[(index + 1)...] {
                for (path, dateA) in a.edits.files {
                    guard let dateB = b.edits.files[path],
                          now.timeIntervalSince(min(dateA, dateB)) < Edits.window else { continue }
                    found.append(Collision(path: path, first: a, second: b, at: max(dateA, dateB)))
                }
            }
        }
        return found.sorted { ($1.at, $0.path) < ($0.at, $1.path) }
    }
}
