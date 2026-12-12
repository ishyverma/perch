import SwiftUI

/// What the droplet says.
enum Alert: Equatable {
    case session(Session)
    /// A used-up limit is full again.
    case limitBack(Limit)
}

@MainActor
final class NotchModel: ObservableObject {
    enum Mode: Equatable { case collapsed, peek, open }
    enum Tab: String, CaseIterable { 
        case now = "Now", skills = "Skills"
        /// Its place, from the left.
        var index: Int { Tab.allCases.firstIndex(of: self)! }
    }
    var tabs: [Tab] { Tab.allCases }

    @Published var sessions: [Session] = []
    @Published var mode: Mode = .collapsed
    /// The pointer has arrived: swell at once, before the panel opens.
    @Published var isHinting = false
    /// Kept after the droplet goes back, so its text does not vanish on the way.
    @Published var alert: Alert?
    @Published var lanes: [RaceLane] = []
    @Published var tab = Tab.now
    /// Nil until the Skills tab has been opened.
    @Published var skills: [Skill]?
    @Published var skillFilter: Agent?
    /// Nil when Claude Code is not installed.
    @Published var isClaudeConnected: Bool?
    /// True once the open panel has stopped moving. Decorative animation waits for it,
    /// so the opening motion gets the whole frame budget.
    @Published var isSettled = false { didSet { if isSettled, !hasBeenOpen { hasBeenOpen = true } } }
    @Published private(set) var hasBeenOpen = false
    /// Highlights a row without the pointer. Used by snapshots; keyboard control can use it later.
    @Published var selectedRow: Int?
    @Published var notch = CGSize(width: 190, height: 32)
    /// False on displays without one, where Perch draws its own and hides it when nothing is running.
    @Published var hasNotch = true

    static let canvas = CGSize(width: 520, height: 680)
    static let openWidth: CGFloat = 400
    static let rowHeight: CGFloat = 46
    static let headerHeight: CGFloat = 36
    static let footerHeight: CGFloat = 38
    static let dropletSize = CGSize(width: 250, height: 38)
    static let maxRows = 6
    static let laneHeight: CGFloat = 38
    static let maxLanes = 4
    static let promptHeight: CGFloat = 34
    static let logoSize: CGFloat = 24
    static let skillFilterHeight: CGFloat = 32
    static let skillsHeight: CGFloat = 318
    /// Panel edge to content. The highlight sits 8 points further out.
    static let margin: CGFloat = 16
    /// Strip under the notch while agents are active. It hangs below the menu bar,
    /// never beside the notch, so it cannot cover menus or status icons.
    static let lipHeight: CGFloat = 22

    var isOpen: Bool { mode == .open }
    /// Other tabs are made ready after the first opening has stopped moving, then kept,
    /// so every visit slides in complete and no opening pays to build them again.
    func keeps(_ page: Tab) -> Bool { tab == page || hasBeenOpen }
    var rows: ArraySlice<Session> { sessions.prefix(Self.maxRows) }
    var working: Int { sessions.filter { $0.state == .working }.count }
    var needsYou: Int { sessions.filter { $0.state == .needsYou }.count }

    /// Agents shown beside the closed notch, most urgent first.
    var agents: [Agent] {
        var seen: [Agent] = []
        for session in sessions where !seen.contains(session.agent) { seen.append(session.agent) }
        return Array(seen.prefix(3))
    }

    var isHidden: Bool { !hasNotch && mode == .collapsed && !showsLip && !isHinting }
    var showsLip: Bool { sessions.contains { $0.state != .idle && $0.state != .open } }
    private let banner: CGFloat = 0
    var raceHeight: CGFloat { lanes.isEmpty ? 0 : CGFloat(lanes.count) * Self.laneHeight + 8 }
    /// Shown until Claude's limits arrive.
    var showsPrompt: Bool { isClaudeConnected != nil && !lanes.contains { $0.limit.agent == .claude } }

    var collapsedSize: CGSize {
        CGSize(width: notch.width, height: notch.height + (showsLip ? Self.lipHeight : 0))
    }

    var size: CGSize {
        if isOpen, tab != .now {
            return CGSize(width: Self.openWidth, height: notch.height + Self.headerHeight + Self.skillsHeight)
        }
        if isOpen {
            let list = sessions.isEmpty ? Self.rowHeight : CGFloat(rows.count) * Self.rowHeight
            return CGSize(width: Self.openWidth, height: notch.height + Self.headerHeight + banner + list + raceHeight
                              + (showsPrompt ? Self.promptHeight : 0) + Self.footerHeight)
        }
        return CGSize(width: collapsedSize.width, height: collapsedSize.height + (isHinting ? 5 : 0))
    }

    /// Where a session's logo sits, measured from the top center.
    func logoPlace(index: Int, session: Session) -> (x: CGFloat, y: CGFloat, size: CGFloat, visible: Bool) {
        if isOpen {
            return (-Self.openWidth / 2 + Self.margin + Self.logoSize / 2,
                    notch.height + Self.headerHeight + banner + (CGFloat(index) + 0.5) * Self.rowHeight, Self.logoSize, true)
        }
        let slot = agents.firstIndex(of: session.agent)
        let isFirst = sessions.first { $0.agent == session.agent }?.id == session.id
        let small: CGFloat = 15
        return (-notch.width / 2 + 12 + small / 2 + CGFloat(slot ?? 0) * 19,
                notch.height + (showsLip ? Self.lipHeight / 2 - 2 : -small), small, showsLip && slot != nil && isFirst)
    }
}
