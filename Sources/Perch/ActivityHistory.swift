import Foundation

/// Remembers when each agent changed state. Kept in memory only, for one day.
struct ActivityHistory {
    struct Record {
        var session: Session
        var changes: [(at: Date, state: SessionState)]
        /// Last edit of each file.
        var files: [String: Date] = [:]
        var endedAt: Date?
        /// For other Macs, which send a count and no names.
        private var sharedCount: Int?
        var fileCount: Int { sharedCount ?? files.count }

        init(session: Session, changes: [(at: Date, state: SessionState)]) { (self.session, self.changes) = (session, changes) }
        init(session: Session, changes: [(at: Date, state: SessionState)], fileCount: Int, endedAt: Date?) {
            (self.session, self.changes, sharedCount, self.endedAt) = (session, changes, fileCount, endedAt)
        }
        /// Files edited in a stretch of time. Other Macs give only the total.
        func files(from start: Date, to end: Date) -> Int { sharedCount ?? files.values.filter { $0 >= start && $0 <= end }.count }
    }

    private struct Key: Hashable { let pid: pid_t; let startedAt: Date; let log: String? }
    private var records: [Key: Record] = [:]
    var all: [Record] { Array(records.values) }

    mutating func note(_ sessions: [Session], at now: Date = Date()) {
        var live = Set<Key>()
        for session in sessions {
            let key = Key(pid: session.pid, startedAt: session.startedAt, log: session.agent == .claude ? nil : session.sessionId)
            live.insert(key)
            var record = records[key] ?? Record(session: session, changes: [])
            record.session = session
            record.endedAt = nil
            if record.changes.last?.state != session.state { record.changes.append((now, session.state)) }
            record.files.merge(session.edits.files, uniquingKeysWith: max)
            records[key] = record
        }
        for key in records.keys where !live.contains(key) && records[key]?.endedAt == nil { records[key]?.endedAt = now }
        records = records.filter { now.timeIntervalSince($0.value.endedAt ?? now) < 86_400 }
    }

    /// Nil when nothing happened worth replaying.
    func recap(from start: Date, to end: Date, others: [Record] = []) -> Recap? {
        let lanes = (all + others).compactMap { RecapLane($0, from: start, to: end) }
            .sorted { ($0.order, $0.session.startedAt, $0.session.pid) < ($1.order, $1.session.startedAt, $1.session.pid) }
        return lanes.isEmpty ? nil : Recap(start: start, end: end, lanes: lanes)
    }
}

struct Recap: Equatable {
    let start: Date
    let end: Date
    let lanes: [RecapLane]
    var title = "While you were away"

    /// Sleep and coffee breaks shorter than this are not worth a replay.
    static let minimumAway: TimeInterval = 5 * 60

    var summary: String {
        func count(_ match: (RecapLane.Outcome) -> Bool) -> Int { lanes.filter { match($0.outcome) }.count }
        let waiting = count { if case .waiting = $0 { true } else { false } }
        let finished = count { if case .finished = $0 { true } else { false } }
        let closed = count { if case .closed = $0 { true } else { false } }
        let working = count { $0 == .working }
        return [waiting > 0 ? "\(waiting) waiting" : nil, finished > 0 ? "\(finished) finished" : nil,
                closed > 0 ? "\(closed) closed" : nil, working > 0 ? "\(working) still working" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// One agent's part of the replay. Places run from 0 (you left) to 1 (you are back).
struct RecapLane: Identifiable, Equatable {
    enum Outcome: Equatable { case waiting(Date), finished(Date), closed(Date), working }
    struct Span: Equatable { let state: SessionState; let from: Double; let to: Double }

    let session: Session
    let spans: [Span]
    let outcome: Outcome
    let files: Int

    var id: String { "\(session.id)-\(session.startedAt.timeIntervalSince1970)" }
    /// The logo stops where the agent stopped.
    var finish: Double { spans.last { $0.state == .working }?.to ?? 0 }

    var order: Int {
        switch outcome {
        case .waiting: 0
        case .finished: 1
        case .closed: 2
        case .working: 3
        }
    }

    init?(_ record: ActivityHistory.Record, from start: Date, to end: Date) {
        let length = end.timeIntervalSince(start)
        guard length > 0 else { return nil }
        let close = min(end, record.endedAt ?? end)
        var spans: [Span] = []
        for (index, change) in record.changes.enumerated() {
            let next = index + 1 < record.changes.count ? record.changes[index + 1].at : close
            let from = max(start, change.at), to = min(close, next)
            guard to > from else { continue }
            spans.append(Span(state: change.state, from: from.timeIntervalSince(start) / length,
                              to: to.timeIntervalSince(start) / length))
        }
        // Agents that sat idle, or never report what they do, have no story to tell.
        guard spans.contains(where: { $0.state == .working }) else { return nil }
        session = record.session
        self.spans = spans
        files = record.files(from: start, to: end)

        let lastChange = record.changes.last(where: { $0.at <= end })
        if let ended = record.endedAt, ended <= end {
            outcome = .closed(ended)
        } else {
            switch lastChange?.state {
            case .needsYou: outcome = .waiting(lastChange!.at)
            case .idle: outcome = .finished(lastChange!.at)
            default: outcome = .working
            }
        }
    }
}
