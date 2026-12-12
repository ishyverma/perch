import AppKit
import CoreServices

/// Finds agents that run inside an app or editor instead of a terminal: the
/// Cursor app, and Codex wherever it runs. They write logs as they work, so a
/// log that is growing means an agent that is working. Read-only.
final class AppAgentSource: @unchecked Sendable {
    private struct Log { var changedAt: Date; var codex: CodexLog?; let startedAt: Date }

    /// Logs quiet for longer than this are past work, not a session.
    private static let recent: TimeInterval = 30 * 60
    private static let workingGap: TimeInterval = 12
    private static let cursor = "com.todesktop.230313mzl4w4u92"

    private let queue = DispatchQueue(label: "perch.apps", qos: .utility)
    private let home: URL
    private let onChange: ([Session]) -> Void
    private var logs: [URL: Log] = [:]
    private var stream: FSEventStreamRef?
    private var recheck: DispatchWorkItem?
    private var last: [Session] = []
    private var apps: [String: pid_t] = [:]

    private var cursorRoot: URL { home.appendingPathComponent(".cursor/projects") }
    private var codexRoot: URL { home.appendingPathComponent(".codex/sessions") }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, onChange: @escaping ([Session]) -> Void) {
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
        queue.async { self.findRecentLogs(); self.watch(); self.publish() }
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
            self.publish()
        }
    }

    // MARK: Reading

    func findRecentLogs() {
        for root in [cursorRoot, codexRoot] {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
            while let file = files?.nextObject() as? URL { note(file) }
        }
    }

    private func note(_ file: URL) {
        guard file.pathExtension == "jsonl", let kind = agent(of: file),
              let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
              let changed = values.contentModificationDate, Date().timeIntervalSince(changed) < Self.recent else { return }
        var log = logs[file] ?? Log(changedAt: changed, codex: kind == .codex ? CodexLog(url: file) : nil, startedAt: values.creationDate ?? changed)
        log.changedAt = changed
        log.codex?.update(folder: nil)
        logs[file] = log
    }

    private func agent(of file: URL) -> Agent? {
        // By name, not by full path: the same folder can be reported through a link.
        if file.path.contains("/.cursor/projects/") { return file.path.contains("/agent-transcripts/") ? .cursor : nil }
        return file.path.contains("/.codex/sessions/") ? .codex : nil
    }

    func sessions(now: Date = Date()) -> [Session] {
        logs = logs.filter { now.timeIntervalSince($0.value.changedAt) < Self.recent }
        var found = logs.compactMap { file, log -> Session? in
            let isGrowing = now.timeIntervalSince(log.changedAt) < Self.workingGap
            if let codex = log.codex {
                let folder = codex.folder
                var session = Session(pid: apps.first { $0.key.hasPrefix("com.openai.") }?.value ?? 0, agent: .codex, sessionId: file.lastPathComponent,
                                      project: folder.map { ($0 as NSString).lastPathComponent } ?? "Codex",
                                      state: codex.state ?? (isGrowing ? .working : .idle), startedAt: log.startedAt, folder: folder)
                // It stopped without saying so, for example when its app was closed.
                if session.state == .working, now.timeIntervalSince(log.changedAt) > 300 { session.state = .idle }
                session.activity = codex.activity
                session.edits = codex.edits
                return session
            }
            guard let pid = apps[Self.cursor] else { return nil }
            return Session(pid: pid, agent: .cursor, sessionId: file.lastPathComponent, project: cursorProject(file),
                           state: isGrowing ? .working : .idle, startedAt: log.startedAt)
        }
        // Open, but with no chat going on.
        if let pid = apps[Self.cursor], !found.contains(where: { $0.agent == .cursor }) {
            found.append(Session(pid: pid, agent: .cursor, sessionId: "app", project: "Cursor", state: .open, startedAt: .distantPast))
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
        let roots = [cursorRoot, codexRoot].filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
        guard !roots.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            let source = Unmanaged<AppAgentSource>.fromOpaque(info).takeUnretainedValue()
            let logs = paths.filter { $0.hasSuffix(".jsonl") }
            guard !logs.isEmpty else { return }
            logs.forEach { source.note(URL(fileURLWithPath: $0)) }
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
        if sessions.contains(where: { $0.state == .working }) {
            let work = DispatchWorkItem { [weak self] in self?.publish() }
            recheck = work
            queue.asyncAfter(deadline: .now() + Self.workingGap / 2, execute: work)
        }
        guard sessions != last else { return }
        last = sessions
        DispatchQueue.main.async { self.onChange(sessions) }
    }
}
