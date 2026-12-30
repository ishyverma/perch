import CoreServices
import Foundation

/// Read-only view of running Claude Code sessions. Event-driven: no polling.
/// All mutable state is confined to `queue`.
final class ClaudeSource {
    private let queue = DispatchQueue(label: "perch.claude", qos: .userInitiated)
    private let configDirs: [URL]
    private let onChange: ([Session]) -> Void
    private var stream: FSEventStreamRef?
    private var transcripts: [String: URL] = [:]
    private var logs: [String: ClaudeLog] = [:]
    private var limits: [String: Limit] = [:]
    private var lastLimits: [Limit]?
    private let onLimits: ([Limit]) -> Void
    private var exitWatchers: [pid_t: DispatchSourceProcess] = [:]
    private var last: [Session]?
    /// Started by a program, not by a person at a prompt.
    private var helpers: Set<pid_t> = []

    init(configDirs: [URL] = ClaudeSource.findConfigDirs(), onChange: @escaping ([Session]) -> Void,
         onLimits: @escaping ([Limit]) -> Void = { _ in }) {
        self.onLimits = onLimits
        self.configDirs = configDirs
        self.onChange = onChange
    }

    /// ~/.claude and siblings such as ~/.claude-work: one per account.
    static func findConfigDirs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names.filter { $0 == ".claude" || $0.hasPrefix(".claude-") }.sorted()
            .map { home.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("sessions").path) }
    }

    func start() {
        queue.async { [self] in
            refresh(changedPaths: nil)
            startWatching()
        }
    }

    func refresh() {
        queue.async { self.refresh(changedPaths: nil) }
    }

    /// One synchronous read, for `--dump`.
    func snapshot() -> [Session] {
        queue.sync { load(changedPaths: nil) }
    }

    private func refresh(changedPaths: [String]?) {
        let sessions = load(changedPaths: changedPaths)
        watchExits(of: sessions)
        refreshLimits()
        guard sessions != last else { return }
        last = sessions
        DispatchQueue.main.async { self.onChange(sessions) }
    }

    private func load(changedPaths: [String]?) -> [Session] {
        let changed = changedPaths.map { Set($0.map { ($0 as NSString).lastPathComponent }) }
        helpers = []
        var found: [(session: Session, dir: URL)] = []
        for dir in configDirs {
            let folder = dir.appendingPathComponent("sessions")
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            // Only .json: the neighbouring .key files hold secrets and are never opened.
            for file in files where file.pathExtension == "json" {
                if let session = readSession(file, configDir: dir) { found.append((session, dir)) }
            }
        }
        let pids = Set(found.map(\.session.pid))
        var sessions: [Session] = []
        // Hidden ones are left out first, so their logs are never read.
        for (session, dir) in found where !(helpers.contains(session.pid) && Self.isHidden(session.pid, among: pids)) {
            var session = session
            let id = session.sessionId
            if logs[id] == nil, let url = transcriptURL(for: id, in: dir) {
                logs[id] = ClaudeLog(url: url)
                logs[id]?.update()
            } else if changed?.contains("\(id).jsonl") ?? true {
                logs[id]?.update()
            }
            session.activity = logs[id]?.activity ?? Activity()
            session.edits = logs[id]?.edits ?? Edits()
            session.turn = logs[id]?.turn ?? Turn()
            session.spent = logs[id]?.spent ?? 0
            session.lastEventAt = logs[id]?.lastEventAt
            sessions.append(session)
        }
        let live = Set(sessions.map(\.sessionId))
        logs = logs.filter { live.contains($0.key) }
        transcripts = transcripts.filter { live.contains($0.key) }
        return sessions
    }

    private func refreshLimits() {
        for dir in configDirs {
            let file = ClaudeConnection(configDir: dir).statusFile
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let date = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date else { continue }
            for limit in Limit.claude(json, account: Self.account(of: dir), observedAt: date) {
                limits[limit.id] = limits[limit.id].map { $0.merged(with: limit) } ?? limit
            }
        }
        let current = limits.values.sorted { $0.id < $1.id }
        guard current != lastLimits else { return }
        lastLimits = current
        DispatchQueue.main.async { self.onLimits(current) }
    }

    /// Nil for the default folder; "work" for ~/.claude-work.
    static func account(of dir: URL) -> String? {
        let folder = dir.lastPathComponent
        return folder == ".claude" ? nil : String(folder.dropFirst(".claude-".count))
    }

    /// Plugins and other agents run Claude in the background, with no window to go to. One that
    /// an app runs for the person, such as T3 Code, still counts.
    private static func isHidden(_ pid: pid_t, among sessions: Set<pid_t>) -> Bool {
        guard TerminalReply.tty(of: pid) == nil else { return false }
        return TerminalJump.owningApp(of: pid) == nil || TerminalJump.ancestors(of: pid).contains(where: sessions.contains)
    }

    private func readSession(_ file: URL, configDir: URL) -> Session? {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawPid = json["pid"] as? Int, let pid = pid_t(exactly: rawPid), pid > 0,
              let sessionId = json["sessionId"] as? String,
              let cwd = json["cwd"] as? String,
              kill(pid, 0) == 0 else { return nil }
        if (json["entrypoint"] as? String)?.hasPrefix("sdk") == true { helpers.insert(pid) }
        return Session(
            pid: pid,
            agent: .claude,
            sessionId: sessionId,
            account: Self.account(of: configDir),
            project: (cwd as NSString).lastPathComponent,
            state: SessionState(claudeStatus: json["status"] as? String),
            startedAt: Date(timeIntervalSince1970: (json["startedAt"] as? Double ?? 0) / 1000),
            folder: cwd,
            title: json["name"] as? String
        )
    }

    /// Looked up by session id, because a session can change folder while it runs.
    private func transcriptURL(for sessionId: String, in dir: URL) -> URL? {
        if let known = transcripts[sessionId] { return known }
        let projects = dir.appendingPathComponent("projects")
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        for folder in folders {
            let url = projects.appendingPathComponent(folder).appendingPathComponent("\(sessionId).jsonl")
            if FileManager.default.fileExists(atPath: url.path) {
                transcripts[sessionId] = url
                return url
            }
        }
        return nil
    }

    private func watchExits(of sessions: [Session]) {
        let live = Set(sessions.map(\.pid))
        for (pid, watcher) in exitWatchers where !live.contains(pid) {
            watcher.cancel()
            exitWatchers[pid] = nil
        }
        for pid in live where exitWatchers[pid] == nil {
            let watcher = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            watcher.setEventHandler { [weak self] in
                // Let the process be reaped, so the liveness check sees it gone.
                self?.queue.asyncAfter(deadline: .now() + 0.2) { self?.refresh(changedPaths: []) }
            }
            watcher.resume()
            exitWatchers[pid] = watcher
        }
    }

    private func startWatching() {
        // The last one holds what the status line reports. Made early so it can be watched.
        let reports = ClaudeConnection(configDir: configDirs.first ?? URL(fileURLWithPath: "/")).support.appendingPathComponent("claude")
        try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let paths = configDirs.flatMap { ["\($0.path)/sessions", "\($0.path)/projects"] } + [reports.path]
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, rawPaths, _, _ in
            guard let info else { return }
            let source = Unmanaged<ClaudeSource>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String] ?? []
            let relevant = paths.filter { path in
                path.hasSuffix(".json") || source.logs.keys.contains { path.hasSuffix("\($0).jsonl") }
            }
            if !relevant.isEmpty { source.refresh(changedPaths: relevant) }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }
}
