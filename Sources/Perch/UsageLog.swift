import Foundation

/// How long each agent worked, by day. Kept on this Mac, for the wrap and for knowing
/// which agent matters most to this person.
struct UsageLog {
    struct Day: Codable, Equatable {
        var agents: [String: Double] = [:]
        var projects: [String: Double] = [:]
        var files = 0
        var finished = 0

        static func + (a: Day, b: Day) -> Day {
            Day(agents: a.agents.merging(b.agents, uniquingKeysWith: +), projects: a.projects.merging(b.projects, uniquingKeysWith: +),
                files: a.files + b.files, finished: a.finished + b.finished)
        }
    }

    private static let keep = 30
    /// A longer silence than this is a sleeping Mac, not work.
    private static let longest: TimeInterval = 15 * 60

    private let file: URL?
    var isKept: Bool { file != nil }
    static var defaultFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Perch/usage.json")
    }
    private(set) var days: [String: Day] = [:]
    private var working: [Session] = []
    private var countedAt: Date?
    private var counted: (day: String, files: Set<String>) = ("", [])
    private var savedAt = Date.distantPast

    /// Without a file, nothing is kept.
    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file) { days = (try? JSONDecoder().decode([String: Day].self, from: data)) ?? [:] }
    }

    mutating func note(_ sessions: [Session], at now: Date = Date()) {
        let day = Self.key(now)
        if let countedAt {
            let time = now.timeIntervalSince(countedAt)
            if time > 0, time < Self.longest {
                for session in working {
                    days[day, default: Day()].agents[session.agent.rawValue, default: 0] += time
                    days[day, default: Day()].projects[session.project, default: 0] += time
                }
            }
        }
        let wasWorking = Set(working.map(\.id))
        let finished = sessions.filter { $0.state == .idle && wasWorking.contains($0.id) }.count
        if finished > 0 { days[day, default: Day()].finished += finished }

        if counted.day != day { counted = (day, []) }
        let midnight = Calendar.current.startOfDay(for: now)
        let fresh = Set(sessions.flatMap { $0.edits.files.filter { $0.value >= midnight }.keys }).subtracting(counted.files)
        if !fresh.isEmpty {
            counted.files.formUnion(fresh)
            days[day, default: Day()].files += fresh.count
        }
        working = sessions.filter { $0.state == .working && $0.mac == nil }
        countedAt = now
        // Often enough to lose little, rarely enough to cost nothing.
        if now.timeIntervalSince(savedAt) > 60 { save(at: now) }
    }

    mutating func save(at now: Date = Date()) {
        savedAt = now
        let oldest = Self.key(now.addingTimeInterval(-Double(Self.keep) * 86_400))
        days = days.filter { $0.key >= oldest }
        guard let file, let data = try? JSONEncoder().encode(days) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The last `count` days, today included.
    func total(days count: Int, now: Date = Date()) -> Day {
        (0..<count).reduce(Day()) { sum, back in
            let date = Calendar.current.date(byAdding: .day, value: -back, to: now) ?? now
            return sum + (days[Self.key(date)] ?? Day())
        }
    }

    /// Nil until something has been used for a minute.
    func mostUsed(now: Date = Date()) -> Agent? {
        total(days: 14, now: now).agents.filter { $0.value >= 60 }
            .max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { Agent(rawValue: $0.key) }
    }

    private static func key(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
}
