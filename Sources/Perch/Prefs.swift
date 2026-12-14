import Foundation

/// Choices made in the settings menu.
enum Prefs {
    enum Alerts: String, CaseIterable {
        case all, needsYou, off
        var name: String {
            switch self {
            case .all: "Everything"
            case .needsYou: "Only When Needed"
            case .off: "Off"
            }
        }
    }

    nonisolated(unsafe) static var store = UserDefaults.standard

    /// Nil follows whichever agent is used most.
    static var mainAgent: Agent? {
        get { store.string(forKey: "mainAgent").flatMap(Agent.init(rawValue:)) }
        set { store.set(newValue?.rawValue, forKey: "mainAgent") }
    }
    static var alerts: Alerts {
        get { store.string(forKey: "alerts").flatMap(Alerts.init(rawValue:)) ?? .all }
        set { store.set(newValue.rawValue, forKey: "alerts") }
    }
    /// Agents that never raise an alert.
    static var muted: Set<Agent> {
        get { Set((store.stringArray(forKey: "mutedAgents") ?? []).compactMap(Agent.init(rawValue:))) }
        set { store.set(newValue.map(\.rawValue).sorted(), forKey: "mutedAgents") }
    }
    static var showsBird: Bool {
        get { !store.bool(forKey: "birdOff") }
        set { store.set(!newValue, forKey: "birdOff") }
    }
    static var usesShortcut: Bool {
        get { !store.bool(forKey: "shortcutOff") }
        set { store.set(!newValue, forKey: "shortcutOff") }
    }
    /// Folders agents ran in, newest first.
    static var recentFolders: [String] {
        get { store.stringArray(forKey: "recentFolders") ?? [] }
        set { store.set(Array(newValue.prefix(10)), forKey: "recentFolders") }
    }
}

/// Decides which changes are worth interrupting someone for.
struct AlertFilter {
    /// Agents that only look finished do not get to say so again this soon.
    static let guessPause: TimeInterval = 10 * 60
    private var saidDone: [String: Date] = [:]

    mutating func allows(_ session: Session, level: Prefs.Alerts, muted: Set<Agent>, now: Date = Date()) -> Bool {
        guard level != .off, !muted.contains(session.agent) else { return false }
        guard session.state == .idle else { return true }
        guard level == .all else { return false }
        if session.isGuess {
            if let last = saidDone[session.id], now.timeIntervalSince(last) < Self.guessPause { return false }
            saidDone = saidDone.filter { now.timeIntervalSince($0.value) < Self.guessPause }
            saidDone[session.id] = now
        }
        return true
    }
}
