import Foundation

/// Finds agents other than Claude running in a terminal. Read-only.
///
/// These agents do not announce a launch, so this looks at the process list
/// every 2 seconds. Hooks will replace it. State is confined to `queue`.
final class TerminalAgentSource {
    private struct Key: Hashable { let pid: pid_t; let name: String; let startedAt: Date }
    private struct Rollout { var log: CodexLog; var modified = Date.distantPast }

    private let queue = DispatchQueue(label: "perch.terminals", qos: .utility)
    private let onChange: ([Session]) -> Void
    private var known: [Key: Agent?] = [:]
    private var rollouts: [pid_t: Rollout] = [:]
    private var timer: DispatchSourceTimer?
    private var last: [Session]?
    private let onLimits: ([Limit]) -> Void
    private var lastLimits: [Limit] = []

    init(onChange: @escaping ([Session]) -> Void, onLimits: @escaping ([Limit]) -> Void = { _ in }) {
        self.onChange = onChange
        self.onLimits = onLimits
    }

    func start() {
        queue.async { self.readLatestLimits() }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(400))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let sessions = scan()
            guard sessions != last else { return }
            last = sessions
            DispatchQueue.main.async { self.onChange(sessions) }
        }
        timer.resume()
        self.timer = timer
    }

    func snapshot() -> [Session] { queue.sync { scan() } }

    private func scan() -> [Session] {
        let processes = Processes.mine()
        let parents = Dictionary(processes.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first })
        var next: [Key: Agent?] = [:]
        var found: [pid_t: (ProcessInfoLite, Agent)] = [:]
        for process in processes where process.hasTerminal {
            let key = Key(pid: process.pid, name: process.name, startedAt: process.startedAt)
            let agent = known[key] ?? Self.agent(for: Processes.arguments(of: process.pid))
            next[key] = .some(agent)
            if let agent, agent != .claude { found[process.pid] = (process, agent) }
        }
        known = next
        rollouts = rollouts.filter { found[$0.key] != nil }

        return found.values.compactMap { process, agent in
            // Some agents run as a launcher plus a child: keep the launcher only.
            var ancestor = parents[process.pid]
            for _ in 0..<20 {
                guard let pid = ancestor, pid > 1 else { break }
                if found[pid]?.1 == agent { return nil }
                ancestor = parents[pid]
            }
            let folder = Processes.workingDirectory(of: process.pid)
            var session = Session(
                pid: process.pid, agent: agent, sessionId: "\(process.pid)",
                project: folder.map { ($0 as NSString).lastPathComponent } ?? agent.name,
                state: .running, startedAt: process.startedAt, folder: folder)
            if agent == .codex, let folder, let rollout = rollout(for: process, folder: folder) {
                session.state = rollout.log.state ?? .idle
                session.activity = rollout.log.activity
                session.edits = rollout.log.edits
                session.turn = rollout.log.turn
                session.spent = rollout.log.spent
                session.lastEventAt = rollout.log.lastEventAt
                session.resumeId = CodexLog.sessionId(of: rollout.log.url)
            }
            return session
        }.sorted(by: Session.inDisplayOrder)
    }

    static func agent(for arguments: [String]) -> Agent? {
        guard let program = arguments.first else { return nil }
        let background: Set = ["app-server", "mcp", "mcp-server", "serve", "--version", "--help"]
        if arguments.dropFirst().contains(where: background.contains) { return nil }
        let name = (program as NSString).lastPathComponent
        if let agent = Agent(command: name) { return agent }
        guard ["node", "bun", "deno"].contains(name) || name.lowercased().hasPrefix("python"),
              let script = arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return nil }
        if script.contains("/cursor-agent/") { return .cursor }
        return Agent(command: ((script as NSString).lastPathComponent as NSString).deletingPathExtension)
    }

    /// Codex does not record its process id, so match on folder and start time.
    private func rollout(for process: ProcessInfoLite, folder: String) -> Rollout? {
        if rollouts[process.pid] == nil {
            rollouts[process.pid] = Self.findRollout(folder: folder, since: process.startedAt).map { Rollout(log: CodexLog(url: $0)) }
        }
        guard var rollout = rollouts[process.pid] else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: rollout.log.url.path)[.modificationDate]) as? Date
        if let modified, modified != rollout.modified {
            rollout.modified = modified
            rollout.log.update(folder: folder)
            publish(rollout.log.limits)
            rollouts[process.pid] = rollout
        }
        return rollout
    }

    private func publish(_ limits: [Limit]) {
        guard let newest = limits.first, newest.observedAt > lastLimits.first?.observedAt ?? .distantPast else { return }
        lastLimits = limits
        DispatchQueue.main.async { self.onLimits(limits) }
    }

    /// The last session usually knows the limits, even when Codex is not running now.
    private func readLatestLimits() {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        func last(in url: URL) -> URL? {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return names.filter { !$0.hasPrefix(".") }.max().map { url.appendingPathComponent($0) }
        }
        guard let file = last(in: root).flatMap(last).flatMap(last).flatMap(last) else { return }
        var log = CodexLog(url: file)
        log.update(folder: nil)
        publish(log.limits)
    }

    private static func findRollout(folder: String, since start: Date) -> URL? {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: start)
        var matches: [(Date, URL)] = []
        for _ in 0..<31 where day <= Date() {
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let path = String(format: "%04d/%02d/%02d", parts.year!, parts.month!, parts.day!)
            let files = (try? FileManager.default.contentsOfDirectory(
                at: root.appendingPathComponent(path), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "jsonl" {
                guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      modified >= start, CodexLog.folder(in: file) == folder else { continue }
                matches.append((modified, file))
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return matches.max { $0.0 < $1.0 }?.1
    }
}
