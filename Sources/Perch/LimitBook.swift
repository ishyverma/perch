import Foundation

/// The latest figure for every limit, whichever way it came.
struct LimitBook: Equatable {
    private var limits: [String: Limit] = [:]
    var all: [Limit] { limits.values.sorted { $0.id < $1.id } }

    /// `isWhole` means the agent was asked just now, so its answer is all there is. A report from
    /// a status line can leave limits out, or repeat an old figure from a chat left open.
    mutating func note(_ new: [Limit], isWhole: Bool) {
        for limit in new {
            guard let old = limits[limit.id] else { limits[limit.id] = limit; continue }
            guard limit.observedAt > old.observedAt else { continue }
            let since = limit.resetsAt.timeIntervalSince(old.resetsAt)
            // Usage only rises within a window, and windows only move on.
            let isRepeat = since < -60 || (since <= 60 && limit.used < old.used)
            if isWhole || !isRepeat { limits[limit.id] = limit }
        }
        guard isWhole else { return }
        for agent in Set(new.map(\.agent)) {
            let mine = new.filter { $0.agent == agent }, ids = Set(mine.map(\.id)), accounts = Set(mine.map(\.account))
            let asked = mine.map(\.observedAt).max() ?? .distantPast
            // One that has reset and not been used since is left out of the answer. It is full, not gone.
            limits = limits.filter { id, limit in
                limit.agent != agent || !accounts.contains(limit.account) || ids.contains(id) || limit.resetsAt <= asked || limit.observedAt > asked
            }
        }
    }

    mutating func forget(_ agent: Agent) { limits = limits.filter { $0.value.agent != agent } }
}

/// Keeps the last figures between launches, so the panel has them at once and the first
/// answer only has to correct them.
struct LimitStore: Sendable {
    let file: URL
    private static let queue = DispatchQueue(label: "perch.limits", qos: .utility)

    static var standard: LimitStore {
        LimitStore(file: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Perch/limits.json"))
    }

    func load() -> [Limit] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Limit].self, from: $0) } ?? []
    }

    func save(_ limits: [Limit]) {
        Self.queue.async { [file] in
            guard let data = try? JSONEncoder().encode(limits) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
    /// Waits for what is being saved.
    func finish() { Self.queue.sync {} }
}
