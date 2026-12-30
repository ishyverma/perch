import SwiftUI

/// What the droplet says.
enum Alert: Equatable {
    case session(Session)
    case crash(Collision)
    /// A used-up limit is full again.
    case limitBack(Limit)
    case approval(Approval)
    /// Going nowhere, and why.
    case stuck(Session, String)
}

@MainActor
final class NotchModel: ObservableObject {
    enum Mode: Equatable { case collapsed, peek, open }
    enum Tab: String, CaseIterable { 
        case now = "Now", skills = "Skills"
        case macs = "Macs"
        /// Its place, from the left.
        var index: Int { Tab.allCases.firstIndex(of: self)! }
    }
    /// Without a site there are no other Macs to show.
    var tabs: [Tab] { account == .noSite ? [.now, .skills] : Tab.allCases }

    @Published var sessions: [Session] = []
    @Published var mode: Mode = .collapsed
    /// The pointer has arrived: swell at once, before the panel opens.
    @Published var isHinting = false
    /// Kept after the droplet goes back, so its text does not vanish on the way.
    @Published var alert: Alert?
    @Published var collision: Collision?
    @Published var lanes: [RaceLane] = []
    /// Fills the panel until it is dealt with.
    @Published var card: Card? { didSet { if card != oldValue { cardNote = nil } } }
    @Published var cardNote: String?
    @Published var cardHeight: CGFloat = 200
    /// Waiting for a yes or no, oldest first.
    @Published var approvals: [Approval] = []
    /// Why each stuck session is stuck.
    @Published var stuck: [String: String] = [:]
    /// Roughly how much of a limit each session used, such as "40% of 5h".
    @Published var shares: [String: String] = [:]
    @Published var best: BestAccount?
    /// Whose limits come first.
    @Published var mainAgent = Agent.claude
    /// Nil without Antigravity's command.
    @Published var isAntigravityConnected: Bool?
    @Published var pet = Pet.nobody
    var showsPet: Bool { pet != .nobody }
    /// What is being written, to whom, and what came of the last one.
    @Published var draft = ""
    @Published var target: Target?
    @Published var composerNote: String?
    /// Changes to put the keyboard in the message box.
    @Published var typing = 0
    /// Agents in a terminal Perch can type into.
    @Published var reachable: Set<String> = []
    /// Messages waiting for a busy agent to be done.
    @Published var queued: [String: [String]] = [:]
    /// Where a new agent can be started, newest first.
    @Published var folders: [String] = []
    /// What each agent said when asked for its limits. Nothing until it has answered.
    @Published var answers: [Agent: LimitAsker.Answer] = [:]
    /// The latest replay, and whether the open panel is showing it.
    @Published var recap: Recap?
    @Published var showsRecap = false
    @Published var account = Account.Status.noSite
    @Published var flow: Flow?
    @Published var tab = Tab.now { didSet { if tab != oldValue { shownHeights[tab] = heights[tab] } } }
    /// What each tab needs for its content, and what the panel gives it now.
    private var heights: [Tab: CGFloat] = [:]
    @Published private var shownHeights: [Tab: CGFloat] = [:]
    /// Nil until the Skills tab has been opened.
    @Published var skills: [Skill]?
    @Published var skillFilter: Agent?
    @Published var macs: [RemoteMac] = []
    @Published var waiting: [WaitingMember] = []
    @Published var team: String?
    @Published var syncStatus = Sync.Status.off
    @Published var isSharing = false
    /// Agents on this Mac that are never shared.
    @Published var privateAgents: Set<String> = []
    @Published var sharesTitles = false
    /// Something happened today that can be replayed.
    @Published var canReplay = false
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

    static let canvas = CGSize(width: 520, height: 760)
    static let openWidth: CGFloat = 400
    static let rowHeight: CGFloat = 46
    static let headerHeight: CGFloat = 36
    static let footerHeight: CGFloat = 38
    static let dropletSize = CGSize(width: 250, height: 38)
    static let maxRows = 6
    static let bannerHeight: CGFloat = 50
    static let laneHeight: CGFloat = 38
    static let maxLanes = 5
    static let bestHeight: CGFloat = 36
    static let composerHeight: CGFloat = 46
    static let promptHeight: CGFloat = 34
    static let logoSize: CGFloat = 24
    static let skillFilterHeight: CGFloat = 32
    static let skillsHeight: CGFloat = 318
    /// What the sign-in and payment card needs, as it reports it.
    @Published var flowHeight: CGFloat = 138
    /// Panel edge to content. The highlight sits 8 points further out.
    static let margin: CGFloat = 16
    /// Strip under the notch while agents are active. It hangs below the menu bar,
    /// never beside the notch, so it cannot cover menus or status icons.
    static let lipHeight: CGFloat = 22

    var isOpen: Bool { mode == .open }

    /// Grows at once. While its tab is in use it does not shrink, or a switch at the
    /// bottom could slide out from under the pointer.
    func report(_ height: CGFloat, for page: Tab) {
        heights[page] = height
        let isInUse = isOpen && tab == page
        if shownHeights[page] != height, !isInUse || height > shownHeights[page] ?? 0 { shownHeights[page] = height }
    }
    func resetHeights() { if shownHeights != heights { shownHeights = heights } }

    /// Other tabs are made ready after the first opening has stopped moving, then kept,
    /// so every visit slides in complete and no opening pays to build them again.
    func keeps(_ page: Tab) -> Bool { tab == page || hasBeenOpen }
    var rows: ArraySlice<Session> { sessions.prefix(Self.maxRows) }
    var working: Int { sessions.filter { $0.state == .working }.count }
    var needsYou: Int { max(approvals.count, sessions.filter { $0.state == .needsYou }.count) }

    /// Agents shown beside the closed notch, most urgent first.
    var agents: [Agent] {
        var seen: [Agent] = []
        for session in sessions where !seen.contains(session.agent) { seen.append(session.agent) }
        return Array(seen.prefix(3))
    }

    var isHidden: Bool { !hasNotch && mode == .collapsed && !showsLip && !isHinting }
    var showsLip: Bool {
        // The bird has somewhere to sleep while agents are open with nothing to do.
        !approvals.isEmpty || sessions.contains { $0.state != .idle && $0.state != .open } || (showsPet && sessions.contains { $0.state == .idle })
    }
    var birdMood: BirdView.Mood {
        let isLow = lanes.contains { lane in
            guard lane.limit.agent == mainAgent, lane.outcome != .wasReset else { return false }
            return lane.left <= 10
        }
        return isLow ? .panicking : working > 0 ? .working : .asleep
    }
    /// From the middle of the notch to the middle of the space between the logos and the count,
    /// which is where the bird looks centered.
    var birdOffset: CGFloat {
        let logos = agents.isEmpty ? 12 : 8 + CGFloat(agents.count) * 19
        // Room for the orb is kept while it is away, so the bird stays put as agents start and stop.
        let count: CGFloat = sessions.count > 1 ? 40 : 27
        return (logos - count) / 2 + pet.offset
    }
    /// Who the next message goes to: the one chosen, or the first that can be written to.
    var aim: Target? {
        switch target {
        case .session(let id) where sessions.contains { $0.id == id }: return target
        case .ready where !ready.isEmpty: return target
        case .new: return target
        default: break
        }
        if let first = sessions.first(where: { reachable.contains($0.id) }) { return .session(first.id) }
        return folders.first.map { .new(mainAgent == .codex ? .codex : .claude, folder: $0) }
    }
    var aimed: Session? { if case .session(let id) = aim { sessions.first { $0.id == id } } else { nil } }
    var ready: [Session] { sessions.filter { $0.state == .idle && reachable.contains($0.id) } }
    var showsComposer: Bool { aim != nil }
    /// The row under a point this far below the top of the panel.
    func row(at y: CGFloat) -> Session? {
        let index = Int(((y - notch.height - Self.headerHeight - banner) / Self.rowHeight).rounded(.down))
        return rows.indices.contains(index) ? rows[index] : nil
    }
    private var banner: CGFloat { collision == nil ? 0 : Self.bannerHeight }
    var raceHeight: CGFloat { lanes.isEmpty ? 0 : CGFloat(lanes.count) * Self.laneHeight + 8 }
    /// Says why the main agent's limits are missing, and what to do about it.
    enum Prompt: Equatable { case connect(Agent), waiting(Agent), needsCommand, none(Agent), asking(Agent), noLimits(Agent), failed(Agent) }
    var prompt: Prompt? {
        if !hasLanes(mainAgent) {
            switch mainAgent {
            case .claude: return isClaudeConnected.map { $0 ? missing(.claude) : .connect(.claude) }
            case .codex: return missing(.codex)
            case .antigravity: return isAntigravityConnected.map { $0 ? missing(.antigravity) : .connect(.antigravity) } ?? .needsCommand
            default: return Prompt.none(mainAgent)
            }
        }
        // Turned on by hand, so it should not stay away without a word.
        if isAntigravityConnected == true, !hasLanes(.antigravity), answers[.antigravity] != .unlimited { return missing(.antigravity) }
        return nil
    }
    private func hasLanes(_ agent: Agent) -> Bool { lanes.contains { $0.limit.agent == agent } }
    private func missing(_ agent: Agent) -> Prompt {
        switch answers[agent] {
        case nil: .asking(agent)
        case .unlimited: .noLimits(agent)
        case .failed: .failed(agent)
        case .limits, .absent: .waiting(agent)
        }
    }
    var showsPrompt: Bool { prompt != nil }

    var collapsedSize: CGSize {
        CGSize(width: notch.width, height: notch.height + (showsLip ? Self.lipHeight : 0))
    }

    var size: CGSize {
        if isOpen, card != nil { return CGSize(width: Self.openWidth, height: notch.height + cardHeight) }
        if isOpen, showsRecap, let recap {
            return CGSize(width: Self.openWidth, height: notch.height + Self.headerHeight
                          + CGFloat(min(recap.lanes.count, Self.maxRows)) * Self.rowHeight + Self.promptHeight + 6)
        }
        if isOpen, flow != nil {
            return CGSize(width: Self.openWidth, height: notch.height + flowHeight)
        }
        if isOpen, tab != .now {
            return CGSize(width: Self.openWidth, height: notch.height + Self.headerHeight + (shownHeights[tab] ?? Self.skillsHeight))
        }
        if isOpen {
            let list = sessions.isEmpty ? Self.rowHeight : CGFloat(rows.count) * Self.rowHeight
            return CGSize(width: Self.openWidth, height: notch.height + Self.headerHeight + banner + list + raceHeight + (showsComposer ? Self.composerHeight : 0)
                              + (showsPrompt ? Self.promptHeight : 0) + (best == nil ? 0 : Self.bestHeight) + Self.footerHeight)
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
