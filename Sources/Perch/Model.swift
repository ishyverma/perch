import Foundation

enum SessionState: Equatable {
    case working, needsYou, idle
    /// The process is running, but the agent does not tell us what it is doing.
    case running
    /// An app that can run agents is open, with none at work.
    case open

    /// Values written by Claude Code to ~/.claude/sessions/<pid>.json (undocumented).
    init(claudeStatus: String?) {
        switch claudeStatus {
        case "busy": self = .working
        case "waiting": self = .needsYou
        case "idle": self = .idle
        default: self = .running
        }
    }

    var sortOrder: Int {
        switch self {
        case .needsYou: 0
        case .working: 1
        case .running: 2
        case .idle: 3
        case .open: 4
        }
    }
}

struct Session: Identifiable, Equatable {
    let pid: pid_t
    let agent: Agent
    let sessionId: String
    /// Set when an agent has more than one account folder.
    var account: String?
    let project: String
    var state: SessionState
    let startedAt: Date
    /// Full path of `project`.
    var folder: String?
    /// What the agent calls this task, if it names one.
    var title: String?
    /// Whose Mac it runs on. Nil for this one.
    var mac: String?
    var activity = Activity()
    var edits = Edits()
    var turn = Turn()
    /// Grows as the session uses its plan.
    var spent = 0.0
    var lastEventAt: Date?
    /// What the agent's own "resume" command needs, where `sessionId` is not it.
    var resumeId: String?
    /// Its state is worked out from files changing, not reported, so "finished" is only likely.
    var isGuess = false

    /// One app can hold several sessions, so the process alone is not enough.
    var id: String { "\(agent.rawValue)-\(pid)-\(sessionId)" }

    var stepText: String {
        switch state {
        case .needsYou: "Needs you"
        case .idle: "Ready for you"
        case .running: "Running"
        case .open: "Open"
        case .working: activity.step ?? "Working"
        }
    }

    static func inDisplayOrder(_ a: Session, _ b: Session) -> Bool {
        (a.state.sortOrder, a.startedAt, a.id) < (b.state.sortOrder, b.startedAt, b.id)
    }
}

/// What the end of a session's log tells us.
struct Activity: Equatable {
    enum Kind { case thinking, searching, running, writing }

    var step: String?
    var kind = Kind.thinking
    var model: String?
    var contextTokens: Int?
}
