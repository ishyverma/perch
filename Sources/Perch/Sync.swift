import Foundation

/// Another Mac's agents, or this one's, as the site reports them.
struct RemoteMac: Decodable, Equatable, Identifiable {
    struct Change: Equatable, Decodable {
        let at: Double
        let state: SessionState
        init(from decoder: Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            at = try pair.decode(Double.self)
            state = SessionState(shared: try pair.decode(String.self))
        }
    }
    struct Remote: Decodable, Equatable {
        let key: String, agent: String, project: String, model: String?, title: String?, state: String
        let files: Int, tokens: Int?, startedAt: Double, endedAt: Double?, changes: [Change]
    }
    let device: String, model: String, email: String, isMe: Bool, isThis: Bool, seen: Double
    let sessions: [Remote]
    var id: String { device }

    enum CodingKeys: String, CodingKey { case device, model, email, isMe = "is_me", isThis = "is_this", seen, sessions }

    /// "This Mac", "Mac mini" for your own, "ana, MacBook Pro" for a teammate's.
    var name: String {
        if isThis { return "This Mac" }
        return isMe ? model : "\(email.prefix { $0 != "@" }), \(model)"
    }
    func isOnline(_ now: Date = Date()) -> Bool { now.timeIntervalSince1970 - seen < 90 }

    /// In the shape the replay uses for this Mac's own sessions.
    var records: [ActivityHistory.Record] {
        sessions.compactMap { remote in
            guard let agent = Agent(rawValue: remote.agent) else { return nil }
            var session = Session(pid: 0, agent: agent, sessionId: "\(device)-\(remote.key)", project: remote.project,
                                  state: SessionState(shared: remote.state), startedAt: Date(timeIntervalSince1970: remote.startedAt))
            session.mac = name
            session.title = remote.title
            session.activity.model = remote.model
            session.activity.contextTokens = remote.tokens
            return ActivityHistory.Record(session: session, changes: remote.changes.map { (Date(timeIntervalSince1970: $0.at), $0.state) },
                                          fileCount: remote.files, endedAt: remote.endedAt.map(Date.init(timeIntervalSince1970:)))
        }
    }
}

extension SessionState {
    init(shared name: String) {
        self = switch name {
        case "working": .working
        case "needsYou": .needsYou
        case "idle": .idle
        case "open": .open
        default: .running
        }
    }
    var sharedName: String {
        switch self {
        case .working: "working"
        case .needsYou: "needsYou"
        case .idle: "idle"
        case .open: "open"
        case .running: "running"
        }
    }
}

/// A teammate who cannot be seen yet, and what is missing.
struct WaitingMember: Decodable, Equatable, Identifiable {
    let email: String, needs: String
    var id: String { email }
    var name: String { String(email.prefix { $0 != "@" }) }
    var reason: String { needs == "mac" ? "Has not signed in on a Mac yet" : "Signed in, sharing is off" }
}

/// Shares this Mac's activity with the person's other Macs and their team, and
/// brings theirs back in the same request. Off until turned on.
@MainActor
final class Sync {
    enum Status: Equatable { case off, waiting, on, offline }

    private struct Sent: Encodable {
        let key: String, agent: String, project: String, model: String?, title: String?, state: String
        let files: Int, tokens: Int?, startedAt: Double, endedAt: Double?, changes: [Change]
        struct Change: Encodable {
            let at: Double, state: String
            func encode(to encoder: Encoder) throws {
                var pair = encoder.unkeyedContainer()
                try pair.encode(at)
                try pair.encode(state)
            }
        }
    }
    private struct Request: Encodable {
        let shares: Bool
        /// Forget everything this Mac shared before, and keep only what is here.
        let replace: Bool
        let sessions: [Sent]
    }
    private struct Reply: Decodable { let team: String?; let macs: [RemoteMac]; let waiting: [WaitingMember]? }

    private let account: Account
    private let defaults: UserDefaults
    /// What the site already has, so only changes are sent.
    private var accepted: [String: Data] = [:]
    private var timer: Timer?
    private var isBusy = false
    /// Something changed while a request was out, so go again right after it.
    private var isBehind = false

    var records: () -> [ActivityHistory.Record] = { [] }
    var onChange: (Status, String?, [RemoteMac], [WaitingMember]) -> Void = { _, _, _, _ in }

    init(account: Account, defaults: UserDefaults = .standard) {
        self.account = account
        self.defaults = defaults
    }

    var isSharing: Bool {
        get { defaults.bool(forKey: "sharesActivity") }
        set {
            defaults.set(newValue, forKey: "sharesActivity")
            accepted = [:]
            // Stopping must reach the site even if the tab closes at once.
            Task { await sync(asking: true) }
        }
    }
    /// Titles can say what a task is about, so they are a separate choice.
    var sharesTitles: Bool {
        get { defaults.bool(forKey: "sharesTitles") }
        set { defaults.set(newValue, forKey: "sharesTitles"); now() }
    }
    /// Agents kept off other Macs, by kind and folder, so the next session there is private too.
    var privateAgents: Set<String> { Set(defaults.stringArray(forKey: "privateAgents") ?? []) }
    nonisolated static func privacyKey(_ session: Session) -> String { "\(session.agent.rawValue)|\(session.folder ?? session.project)" }

    /// The site is told to start over instead of being told what to hide, so a
    /// private project's name is never sent.
    func togglePrivate(_ session: Session) {
        defaults.set(privateAgents.symmetricDifference([Self.privacyKey(session)]).sorted(), forKey: "privateAgents")
        defaults.set(defaults.integer(forKey: "replaceActivity") + 1, forKey: "replaceActivity")
        Task { await sync(asking: true) }
    }

    /// The Macs tab is on screen, so keep it close to live.
    var isWatched = false { didSet { if isWatched != oldValue { schedule(); if isWatched { now() } } } }

    func start() { schedule(); now() }
    func now() { Task { await sync() } }

    private func schedule() {
        timer?.invalidate()
        let seconds = isWatched ? 3.0 : 30
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.now() } }
        timer.tolerance = seconds / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// `asking` fetches even when this Mac neither shares nor shows the tab.
    func sync(asking: Bool = false) async {
        // Not sharing and not looking: there is nothing to say or ask.
        guard case .signedIn = account.status, isSharing || isWatched || asking else { return }
        guard !isBusy else { return isBehind = true }
        isBusy = true
        defer {
            isBusy = false
            if isBehind { isBehind = false; now() }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Kept until the site confirms, even if Perch quits or the Mac is offline.
        let replace = defaults.integer(forKey: "replaceActivity"), hidden = privateAgents
        if replace > 0 { accepted = [:] }
        var changed: [(key: String, data: Data, item: Sent)] = []
        if isSharing {
            for item in records().filter({ !hidden.contains(Self.privacyKey($0.session)) }).compactMap(Self.item(titles: sharesTitles)).prefix(60) {
                guard let data = try? encoder.encode(item), accepted[item.key] != data else { continue }
                changed.append((item.key, data, item))
            }
        }
        do {
            let reply = try await account.post("api/sync", body: encoder.encode(Request(shares: isSharing, replace: replace > 0, sessions: changed.map(\.item))))
            let result = try JSONDecoder().decode(Reply.self, from: reply)
            if replace > 0, defaults.integer(forKey: "replaceActivity") == replace { defaults.removeObject(forKey: "replaceActivity") }
            for item in changed { accepted[item.key] = item.data }
            onChange(isSharing ? .on : .off, result.team, result.macs, result.waiting ?? [])
        } catch {
            onChange(.offline, nil, [], [])
        }
    }

    /// Only these fields leave the Mac: no prompts, code, paths or file names.
    private static func item(titles: Bool) -> (ActivityHistory.Record) -> Sent? {
        { record in
            let session = record.session
            guard session.state != .open, !record.changes.isEmpty else { return nil }
            return Sent(key: "\(session.agent.rawValue)-\(session.pid)-\(Int(session.startedAt.timeIntervalSince1970))-\(session.sessionId.suffix(60))",
                        agent: session.agent.rawValue, project: String(session.project.prefix(120)), model: session.activity.model.map { String($0.prefix(80)) },
                        title: titles ? session.title.map { String($0.prefix(160)) } : nil, state: session.state.sharedName,
                        files: record.fileCount, tokens: session.activity.contextTokens, startedAt: max(session.startedAt.timeIntervalSince1970, 1.6e9),
                        endedAt: record.endedAt?.timeIntervalSince1970,
                        changes: record.changes.suffix(300).map { Sent.Change(at: $0.at.timeIntervalSince1970.rounded(), state: $0.state.sharedName) })
        }
    }
}
