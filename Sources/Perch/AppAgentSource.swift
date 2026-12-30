import AppKit
import CoreServices

/// Finds agents that run inside an app or editor instead of a terminal: the
/// Cursor and Antigravity apps, and Codex wherever it runs. They write logs as they
/// work, so a log that is growing means an agent that is working. Read-only.
final class AppAgentSource: @unchecked Sendable {
    private struct Log {
        var changedAt: Date
        var codex: CodexLog?
        let startedAt: Date
        /// When the current run of changes began.
        var burst: Date
        var agent = Agent.codex
    }

    /// Logs quiet for longer than this are past work, not a session.
    private static let recent: TimeInterval = 30 * 60
    private static let workingGap: TimeInterval = 12
    /// Cursor and Antigravity never say they are done. They also go quiet between steps, while
    /// they think or wait for a command, so a short silence must not count as finished.
    private static let guessGap: TimeInterval = 60
    private static func gap(for agent: Agent) -> TimeInterval { agent == .codex ? workingGap : guessGap }
    private static let cursor = "com.todesktop.230313mzl4w4u92"
    /// Apps shown as open while no agent in them is at work.
    private static let apps: [(id: String, agent: Agent, name: String)] = [
        (cursor, .cursor, "Cursor"), ("com.google.antigravity", .antigravity, "Antigravity"),
        ("com.google.antigravity-ide", .antigravity, "Antigravity IDE"), ("ai.opencode.desktop", .opencode, "OpenCode"),
    ]

    private let queue = DispatchQueue(label: "perch.apps", qos: .utility)
    private let home: URL
    private let onChange: ([Session]) -> Void
    /// Codex in an app reports limits too.
    private let onLimits: ([Limit]) -> Void
    private var limitsAt = Date.distantPast
    private var logs: [URL: Log] = [:]
    private var stream: FSEventStreamRef?
    private var recheck: DispatchWorkItem?
    private var last: [Session] = []
    private var apps: [String: pid_t] = [:]

    private var cursorRoot: URL { home.appendingPathComponent(".cursor/projects") }
    private var codexRoot: URL { home.appendingPathComponent(".codex/sessions") }
    /// Antigravity has a folder each for its app, its editor and its command. Chats are
    /// encrypted, and never opened: only the time they changed is used.
    private var antigravityRoots: [URL] {
        let root = home.appendingPathComponent(".gemini")
        return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("antigravity") }.sorted()
            .flatMap { name in ["conversations", "brain"].map { root.appendingPathComponent(name).appendingPathComponent($0) } }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    private var roots: [URL] { [cursorRoot, codexRoot].filter { FileManager.default.fileExists(atPath: $0.path) } + antigravityRoots }
    private var watched: [URL] = []
    private var isStarted = false

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, onLimits: @escaping ([Limit]) -> Void = { _ in }, onChange: @escaping ([Session]) -> Void) {
        self.onLimits = onLimits
        self.home = home
        self.onChange = onChange
    }

    @MainActor
    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshApps() }
        }
        refreshApps()
        queue.async { self.isStarted = true; self.findRecentLogs(); self.watch(); self.publish() }
    }

    private static func runningApps() -> [(String, pid_t)] {
        NSWorkspace.shared.runningApplications.compactMap { app in app.bundleIdentifier.map { ($0, app.processIdentifier) } }
    }

    /// One synchronous read, for `--dump`.
    func snapshot() -> [Session] {
        apps = Dictionary(Self.runningApps(), uniquingKeysWith: { first, _ in first })
        findRecentLogs()
        return sessions()
    }

    private func refreshApps() {
        let running = Self.runningApps()
        queue.async {
            self.apps = Dictionary(running, uniquingKeysWith: { first, _ in first })
            // An agent used for the first time has just made its folder.
            if self.isStarted, self.roots != self.watched { self.watch() }
            self.publish()
        }
    }

    // MARK: Reading

    func findRecentLogs() {
        // Cursor keeps far more beside its chats, and only the chats say anything.
        let projects = (try? FileManager.default.contentsOfDirectory(at: cursorRoot, includingPropertiesForKeys: nil)) ?? []
        for root in roots.filter({ $0 != cursorRoot }) + projects.map({ $0.appendingPathComponent("agent-transcripts") }) {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
            while let file = files?.nextObject() as? URL { note(file) }
        }
    }

    private func note(_ file: URL) {
        guard let kind = agent(of: file),
              let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
              let changed = values.contentModificationDate, Date().timeIntervalSince(changed) < Self.recent else { return }
        let chat = kind == .antigravity ? antigravityChat(file) : file
        var log = logs[chat] ?? Log(changedAt: changed, codex: kind == .codex ? CodexLog(url: file) : nil, startedAt: values.creationDate ?? changed, burst: changed, agent: kind)
        if changed.timeIntervalSince(log.changedAt) > Self.gap(for: kind) { log.burst = changed }
        log.changedAt = max(changed, log.changedAt)
        log.codex?.update(folder: nil)
        logs[chat] = log
        if let limits = log.codex?.limits, let at = limits.first?.observedAt, at > limitsAt {
            limitsAt = at
            DispatchQueue.main.async { self.onLimits(limits) }
        }
    }

    private func agent(of file: URL) -> Agent? {
        // By name, not by full path: the same folder can be reported through a link.
        if file.path.contains("/.gemini/antigravity") {
            return file.path.contains("/conversations/") || file.path.contains("/brain/") ? .antigravity : nil
        }
        guard file.pathExtension == "jsonl" else { return nil }
        if file.path.contains("/.cursor/projects/") { return file.path.contains("/agent-transcripts/") ? .cursor : nil }
        return file.path.contains("/.codex/sessions/") ? .codex : nil
    }

    /// One chat writes several files: "antigravity/conversations/<id>.pb" and "antigravity/brain/<id>/...".
    private func antigravityChat(_ file: URL) -> URL {
        let parts = file.pathComponents
        guard let at = parts.lastIndex(where: { $0 == "conversations" || $0 == "brain" }), at + 1 < parts.count else { return file }
        return URL(fileURLWithPath: parts[..<at].joined(separator: "/")).appendingPathComponent(String(parts[at + 1].prefix { $0 != "." }))
    }

    /// Set by the process list: the command has a row already, which only lacks what it is doing.
    static func fill(_ terminals: [Session], from apps: [Session]) -> [Session] {
        let chats = apps.filter { $0.agent == .antigravity && $0.pid == 0 }
        // With two open there is no telling which chat belongs to which.
        guard let chat = chats.max(by: { $0.startedAt < $1.startedAt }), terminals.filter({ $0.agent == .antigravity }).count == 1 else { return terminals }
        return terminals.map { session in
            var session = session
            if session.agent == .antigravity { session.isGuess = true; session.state = chats.contains { $0.state == .working } ? .working : chat.state }
            return session
        }
    }

    /// Codex runs as its own process inside every app that uses it. When none is left, its
    /// sessions are over. The ones Perch starts to ask for limits do not count.
    private static func isCodexRunning() -> Bool {
        let all = Processes.mine(), parents = Dictionary(all.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first }), me = getpid()
        return all.contains { process in
            guard process.name.hasPrefix("codex") else { return false }
            var pid: pid_t? = process.pid
            for _ in 0..<5 { pid = pid.flatMap { parents[$0] }; if pid == me { return false } }
            return true
        }
    }
    /// Replaced in tests.
    var isCodexAlive: () -> Bool = AppAgentSource.isCodexRunning

    func sessions(now: Date = Date()) -> [Session] {
        logs = logs.filter { now.timeIntervalSince($0.value.changedAt) < Self.recent }
        let isCodexAlive = logs.values.contains { $0.codex?.origin == .app } && isCodexAlive()
        var found = logs.compactMap { file, log -> Session? in
            let isGrowing = now.timeIntervalSince(log.changedAt) < Self.gap(for: log.agent)
            if let codex = log.codex {
                let folder = codex.folder
                switch codex.origin {
                // Its terminal is watched directly, and knows when it has closed.
                case .terminal, .subagent: return nil
                // Nobody comes back to a script, so it is gone once it is done.
                case .script: if codex.state != .working || now.timeIntervalSince(log.changedAt) > 300 { return nil }
                case .app: if !isCodexAlive { return nil }
                }
                var session = Session(pid: apps.first { $0.key.hasPrefix("com.openai.") }?.value ?? 0, agent: .codex, sessionId: file.lastPathComponent,
                                      project: folder.map { ($0 as NSString).lastPathComponent } ?? "Codex",
                                      state: codex.state ?? (isGrowing ? .working : .idle), startedAt: log.startedAt, folder: folder)
                // It stopped without saying so, for example when its app was closed.
                if session.state == .working, now.timeIntervalSince(log.changedAt) > 300 { session.state = .idle }
                session.activity = codex.activity
                session.edits = codex.edits
                session.turn = codex.turn
                session.spent = codex.spent
                session.lastEventAt = codex.lastEventAt
                session.resumeId = CodexLog.sessionId(of: file)
                return session
            }
            if log.agent == .antigravity {
                let isCommand = file.path.contains("/antigravity-cli/")
                let app = Self.apps.first { $0.agent == .antigravity && apps[$0.id] != nil }
                // Opening an old chat touches it once. Work keeps touching it.
                let isWorking = isGrowing && log.changedAt.timeIntervalSince(log.burst) >= 3
                guard isCommand || app != nil, isWorking || log.changedAt.timeIntervalSince(log.burst) >= 3 else { return nil }
                return Session(pid: isCommand ? 0 : app.flatMap { apps[$0.id] } ?? 0, agent: .antigravity, sessionId: file.lastPathComponent,
                               project: app?.name ?? "Antigravity", state: isWorking ? .working : .idle, startedAt: log.startedAt, isGuess: true)
            }
            guard let pid = apps[Self.cursor] else { return nil }
            return Session(pid: pid, agent: .cursor, sessionId: file.lastPathComponent, project: cursorProject(file),
                           state: isGrowing ? .working : .idle, startedAt: log.startedAt, isGuess: true)
        }
        // Open, but with no chat going on.
        for app in Self.apps {
            guard let pid = apps[app.id], !found.contains(where: { $0.pid == pid }) else { continue }
            found.append(Session(pid: pid, agent: app.agent, sessionId: "app", project: app.name, state: .open, startedAt: .distantPast))
        }
        return found.sorted(by: Session.inDisplayOrder)
    }

    /// ".../projects/Users-me-work-my-app/..." is ~/work/my-app. A dash can be
    /// a slash or a real dash, so take the longest name that exists at each step.
    private func cursorProject(_ file: URL) -> String {
        let slug = file.path.components(separatedBy: "/.cursor/projects/").last?.prefix { $0 != "/" } ?? ""
        var words = slug.split(separator: "-").map(String.init)[...]
        var folder = URL(fileURLWithPath: "/"), name = words.last ?? "Cursor"
        while !words.isEmpty {
            let match = (1...words.count).reversed().first { count in
                FileManager.default.fileExists(atPath: folder.appendingPathComponent(words.prefix(count).joined(separator: "-")).path)
            }
            guard let match else { name = words.joined(separator: "-"); break }
            name = words.prefix(match).joined(separator: "-")
            folder.appendPathComponent(name)
            words = words.dropFirst(match)
        }
        return name
    }

    // MARK: Watching

    private func watch() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        watched = roots
        let roots = watched.map(\.path)
        guard !roots.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            let source = Unmanaged<AppAgentSource>.fromOpaque(info).takeUnretainedValue()
            let logs = paths.map { URL(fileURLWithPath: $0) }.filter { source.agent(of: $0) != nil }
            guard !logs.isEmpty else { return }
            logs.forEach(source.note)
            source.publish()
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func publish() {
        let sessions = sessions()
        // Going quiet makes no event, so look again once the working ones have had time to.
        recheck?.cancel()
        // Closing Codex makes no event either.
        if sessions.contains(where: { $0.state == .working || $0.agent == .codex }) {
            let work = DispatchWorkItem { [weak self] in self?.publish() }
            recheck = work
            queue.asyncAfter(deadline: .now() + Self.workingGap / 2, execute: work)
        }
        guard sessions != last else { return }
        last = sessions
        DispatchQueue.main.async { self.onChange(sessions) }
    }
}
