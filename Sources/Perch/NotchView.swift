import SwiftUI
import ThinkingOrbsKit

struct NotchActions {
    var select: (Session) -> Void = { _ in }
    var dismissCrash: () -> Void = {}
    var toggleClaude: () -> Void = {}
    var showRecap: () -> Void = {}
    var endRecap: () -> Void = {}
    var togglePrivate: (Session) -> Void = { _ in }
    var showMenu: () -> Void = {}
    var signIn: () -> Void = {}
    var toggleSharing: () -> Void = {}
    var toggleTitles: () -> Void = {}
    var openTeam: () -> Void = {}
    var endFlow: () -> Void = {}
    var shareFromWelcome: () -> Void = {}
    var revealSkill: (Skill) -> Void = { _ in }
    var showFinished: (Session) -> Void = { _ in }
    var startBest: () -> Void = {}
    var connectAntigravity: () -> Void = {}
    var sendDraft: () -> Void = {}
    var chooseTarget: () -> Void = {}
    var stopTarget: () -> Void = {}
    var retryLimits: (Agent) -> Void = { _ in }
    var card = CardActions()
}

struct NotchView: View {
    @ObservedObject var model: NotchModel
    let actions: NotchActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            droplet
            Glass(isOpen: model.isOpen, solidHeight: model.notch.height + 12, height: model.size.height, neck: model.notch.height) { silhouette }
                .opacity(model.isHidden ? 0 : 1)
                .animation(motion(Motion.swap), value: model.isHidden)
            ZStack(alignment: .top) {
                lip
                panel
                logos
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .mask { silhouette }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Color.ink)
    }

    private func motion(_ animation: Animation) -> Animation { reduceMotion ? Motion.reduced : animation }

    // MARK: Shape

    private var silhouette: some View {
        let neck = model.notch
        return Animated(value: model.size.width) { width in
            Animated(value: model.size.height) { height in
                NotchShape(width: width, height: height, neck: neck).fill(.black)
            }
            .animation(motion(Motion.height(opening: model.isOpen)), value: model.size.height)
        }
        .animation(motion(Motion.width(opening: model.isOpen)), value: model.size.width)
    }

    private var droplet: some View {
        let showing = model.mode == .peek
        let animation = motion(showing ? Motion.droplet : Motion.dropletReturn)
        let notch = model.collapsedSize
        let size = NotchModel.dropletSize
        return Animated(value: showing ? 1 : 0) { progress in
            ZStack(alignment: .top) {
                Droplet(progress: progress, notch: notch, size: size)
                if let alert = model.alert {
                    // Rides on the drop, and appears only once the drop is wide enough to hold it.
                    alertLabel(alert, isShowing: showing)
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(0.8 + 0.2 * progress)
                        .offset(y: Droplet.centerY(progress, notch: notch, size: size) - size.height / 2)
                        .opacity(min(1, max(0, (progress - 0.8) / 0.2)))
                }
            }
        }
        .frame(width: 400, height: notch.height + 76, alignment: .top)
        .animation(animation, value: showing)
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .accessibilityHidden(!showing)
    }

    private func alertLabel(_ alert: Alert, isShowing: Bool) -> some View {
        HStack(spacing: 10) {
            switch alert {
            case .session(let session):
                Logo(agent: session.agent, size: 20)
                Text(session.project).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(session.stepText).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(session.state == .needsYou ? Color.warn : Color.good)
            case .crash(let collision):
                BumpingLogos(collision: collision, size: 17, plays: isShowing)
                Text(collision.file).font(.system(size: 13, weight: .semibold)).truncationMode(.middle)
                Spacer(minLength: 8)
                Text("Both editing").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.warn)
                    .layoutPriority(1)
            case .limitBack(let limit):
                Logo(agent: limit.agent, size: 20)
                Text(limit.name).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text("Full again").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.good)
            case .approval(let approval):
                Logo(agent: .claude, size: 20)
                Text(approval.project).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(approval.summary).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.warn).layoutPriority(1)
            case .stuck(let session, let reason):
                Logo(agent: session.agent, size: 20)
                Text(session.project).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(session.turn.isLooping ? "Keeps failing" : reason).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.warn).layoutPriority(1)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 16)
    }

    // MARK: Logos

    private var logos: some View {
        // Over the first page, and moves exactly as it does. Closed, the logos belong to
        // the notch, whatever tab was open.
        Strip(index: model.isOpen ? model.tab.index : 0, step: NotchModel.openWidth, isAnimated: model.isOpen && !reduceMotion,
              size: NotchModel.canvas, isOpen: { false }, pages: [AnyView(Logos(model: model))])
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Closed

    private var needsAttention: Bool { model.needsYou > 0 || model.collision != nil }
    private var attentionSymbol: String { model.collision != nil ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill" }

    private var lip: some View {
        HStack(spacing: 5) {
            if needsAttention {
                Image(systemName: attentionSymbol).foregroundStyle(Color.warn)
                    .font(.system(size: 12, weight: .semibold))
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else if model.working > 0 {
                Orb(session: model.sessions.first { $0.state == .working }, size: 15, isRunning: !model.isOpen)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            if model.sessions.count > 1 {
                Text("\(model.sessions.count)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .padding(.trailing, 12)
        .frame(width: model.notch.width, height: NotchModel.lipHeight - 4, alignment: .trailing)
        .overlay {
            if model.showsPet {
                BirdView(pet: model.pet, mood: model.birdMood, isMoving: model.showsLip && !model.isOpen && !reduceMotion)
                    .offset(x: model.birdOffset).accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white).environment(\.colorScheme, .dark)
        .offset(y: model.notch.height)
        .opacity(model.showsLip && !model.isOpen ? 1 : 0)
        .animation(motion(Motion.content(showing: !model.isOpen)), value: model.isOpen)
        .animation(motion(Motion.swap), value: model.sessions)
    }

    // MARK: Open

    private var panel: some View {
        ZStack(alignment: .top) {
            if let card = model.card {
                CardView(card: card, waiting: max(0, model.approvals.count - 1), note: model.cardNote, actions: actions.card, select: actions.select) { model.cardHeight = $0 }
                    .transition(.opacity)
            } else if let flow = model.flow {
                FlowView(flow: flow, actions: actions) { model.flowHeight = $0 }.transition(.opacity)
            } else if model.showsRecap, let recap = model.recap {
                RecapView(recap: recap, isPlaying: model.isSettled, onSelect: actions.select, onBack: actions.endRecap)
                    .transition(.opacity)
            } else {
                agentsPanel.transition(.opacity)
            }
        }
        .animation(motion(Motion.content(showing: true)), value: model.showsRecap)
        .animation(motion(Motion.content(showing: true)), value: model.card == nil)
        .animation(motion(Motion.content(showing: true)), value: model.flow)
        .frame(width: NotchModel.openWidth)
        .padding(.top, model.notch.height)
        // One entrance for the whole panel; rows do not animate separately.
        .scaleEffect(model.isOpen || reduceMotion ? 1 : 0.96, anchor: .top)
        .opacity(model.isOpen ? 1 : 0)
        .animation(motion(Motion.content(showing: model.isOpen)), value: model.isOpen)
        .allowsHitTesting(model.isOpen)
        .accessibilityHidden(!model.isOpen)
    }

    private var agentsPanel: some View {
        VStack(spacing: 0) {
            header.frame(height: NotchModel.headerHeight)
            pages
            .frame(height: 0, alignment: .top)
        }
    }

    private var pages: some View {
        let top = model.notch.height + NotchModel.headerHeight
        var pages = [AnyView(NowPage(model: model, actions: actions)), AnyView(SkillsPage(model: model, actions: actions))]
        pages.append(AnyView(MacsPage(model: model, actions: actions)))
        return Strip(index: model.tab.index, step: NotchModel.openWidth, isAnimated: model.isOpen && !reduceMotion,
                     size: CGSize(width: NotchModel.openWidth, height: NotchModel.canvas.height - top),
                     origin: CGPoint(x: (NotchModel.canvas.width - NotchModel.openWidth) / 2, y: top),
                     isOpen: { [weak model] in model?.isOpen ?? false }, pages: pages)
    }

    private var header: some View {
        HStack {
            ZStack(alignment: .leading) {
                Text(summary).font(.system(size: 13, weight: .semibold))
                    // The old one goes at once, so the two are never read together.
                    .id(summary).transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            .animation(motion(Motion.content(showing: true)), value: summary)
            Spacer()
            SlidingPicker(values: model.tabs, selection: $model.tab, height: 24) { tab in
                Text(tab.rawValue).font(.system(size: 12, weight: .medium))
            }
            .padding(.trailing, -8)
        }
        .padding(.horizontal, NotchModel.margin)
    }

    private var summary: String {
        if model.tab == .macs { return model.team ?? "Your Macs" }
        if model.tab == .skills { return model.skills.map { $0.count == 1 ? "1 skill" : "\($0.count) skills" } ?? "Skills" }
        if model.sessions.isEmpty { return "All quiet" }
        let parts = [model.needsYou > 0 ? (model.needsYou == 1 ? "1 needs you" : "\(model.needsYou) need you") : nil,
                     model.working > 0 ? "\(model.working) working" : nil].compactMap { $0 }
        if parts.isEmpty { return model.sessions.count == 1 ? "1 agent open" : "\(model.sessions.count) agents open" }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Pages

private struct NowPage: View {
    @ObservedObject var model: NotchModel
    let actions: NotchActions

    var body: some View {
        VStack(spacing: 0) {
            if let collision = model.collision {
                CrashBanner(collision: collision, plays: model.isSettled, onDismiss: actions.dismissCrash)
            }
            if model.sessions.isEmpty {
                Text("Start an agent and it will show up here")
                    .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, NotchModel.margin)
                    .frame(height: NotchModel.rowHeight, alignment: .top)
            } else {
                SessionList(sessions: model.rows, isOpen: model.isOpen && model.tab == .now, isSettled: model.isSettled,
                            selectedRow: model.selectedRow, stuck: model.stuck, shares: model.shares, queued: model.queued.mapValues(\.count),
                            onSelect: actions.select, onDetails: actions.showFinished)
            }
            if model.showsComposer { Composer(model: model, actions: actions).frame(height: NotchModel.composerHeight) }
            if !model.lanes.isEmpty {
                RaceView(lanes: model.lanes, isOpen: model.isOpen).frame(height: model.raceHeight)
            }
            if let wanted = model.prompt { prompt(wanted).frame(height: NotchModel.promptHeight) }
            if let best = model.best { start(best).frame(height: NotchModel.bestHeight) }
            footer.frame(height: NotchModel.footerHeight)
        }
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.paper)
                .padding(.horizontal, 11).frame(height: 22).background(Color.ink, in: Capsule())
        }
        .buttonStyle(PressStyle())
    }

    /// Where to start the next session: the account with the most room.
    private func start(_ best: BestAccount) -> some View {
        HStack {
            Text("Most room: \(best.name), \(best.left)% left").lineLimit(1).monospacedDigit()
            Spacer()
            pill("Start here", action: actions.startBest)
        }
        .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.85))
        .padding(.horizontal, NotchModel.margin)
    }

    private func prompt(_ prompt: NotchModel.Prompt) -> some View {
        HStack {
            switch prompt {
            case .connect(let agent):
                Text("See how much \(agent.name) you have left")
                Spacer()
                pill("Connect", action: agent == .claude ? actions.toggleClaude : actions.connectAntigravity)
            case .waiting(let agent): Text("\(agent.name) limits appear after its next reply")
            case .needsCommand: Text("Antigravity limits need its agy command")
            case .none(let agent): Text("\(agent.name) does not share its limits")
            case .asking(let agent): Text("Asking \(agent.name) for your limits")
            case .noLimits(let agent): Text("\(agent.name) reports no limits on your plan")
            case .failed(let agent):
                Text("\(agent.name) did not answer. Is it signed in?")
                Spacer()
                pill("Try again") { actions.retryLimits(agent) }
            }
        }
        .lineLimit(1)
        .font(.system(size: 12)).foregroundStyle(Color.ink.opacity(0.75))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, NotchModel.margin)
    }

    private var footer: some View {
        HStack {
            let hidden = model.sessions.count - model.rows.count
            if hidden > 0 { Text("\(hidden) more not shown") }
            switch model.account {
            case .noSite: EmptyView()
            case .signedOut: pill("Sign in", action: actions.signIn)
            case .signedIn(let email): Text(email).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if model.canReplay {
                Button("Replay today", action: actions.showRecap).buttonStyle(PressStyle())
            }
            Button(action: actions.showMenu) {
                Image(systemName: "gearshape.fill").font(.system(size: 12)).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle()).accessibilityLabel("Settings").padding(.trailing, -6)
        }
        .font(.system(size: 11)).foregroundStyle(Color.ink.opacity(0.72))
        .padding(.horizontal, NotchModel.margin)
    }
}

private struct SkillsPage: View {
    @ObservedObject var model: NotchModel
    let actions: NotchActions

    var body: some View {
        if model.keeps(.skills) {
            SkillsView(skills: model.skills, filter: $model.skillFilter, onSelect: actions.revealSkill, isOpen: model.isOpen && model.tab == .skills)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.report($0, for: .skills) }
                .accessibilityHidden(model.tab != .skills)
        }
    }
}

private struct MacsPage: View {
    @ObservedObject var model: NotchModel
    let actions: NotchActions

    var body: some View {
        if model.keeps(.macs) { 
            MacsView(model: model, actions: actions)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.report($0, for: .macs) }
                .accessibilityHidden(model.tab != .macs)
        }
    }
}

/// One view per session for both states, so a logo travels from the notch to its row.
private struct Logos: View {
    @ObservedObject var model: NotchModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func motion(_ animation: Animation) -> Animation { reduceMotion ? Motion.reduced : animation }

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, session in
                let place = model.logoPlace(index: index, session: session)
                Logo(agent: session.agent, size: NotchModel.logoSize)
                    // Beside the closed notch, which is black in every theme.
                    .environment(\.colorScheme, model.isOpen ? colorScheme : .dark)
                    .opacity(place.visible ? 1 : 0)
                    .scaleEffect(place.size / NotchModel.logoSize)
                    .offset(x: place.x, y: place.y - NotchModel.logoSize / 2)
                    .zIndex(Double(-index))
                    .animation(motion(Motion.logo(index: index, opening: model.isOpen)), value: model.isOpen)
                    .animation(motion(Motion.swap), value: model.sessions.map(\.id))
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(motion(Motion.swap), value: model.sessions.map(\.id))
        // The replay and the sign-in steps draw their own.
        .opacity(model.isOpen && (model.showsRecap || model.flow != nil || model.card != nil) ? 0 : 1)
        .animation(motion(Motion.content(showing: true)), value: model.flow)
        .animation(motion(Motion.content(showing: true)), value: model.card == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Rows

private struct SessionList: View {
    let sessions: ArraySlice<Session>
    let isOpen: Bool
    let isSettled: Bool
    let selectedRow: Int?
    let stuck: [String: String]
    let shares: [String: String]
    let queued: [String: Int]
    let onSelect: (Session) -> Void
    let onDetails: (Session) -> Void

    var body: some View {
        HighlightRows(count: sessions.count, rowHeight: NotchModel.rowHeight, isOpen: isOpen, selectedRow: selectedRow,
                      tint: { index in session(index)?.agent.tint ?? Color.ink }) {
            VStack(spacing: 0) {
                ForEach(sessions) { session in
                    Button { onSelect(session) } label: {
                        SessionRow(session: session, isOpen: isOpen, isSettled: isSettled, stuck: stuck[session.id], share: shares[session.id], queued: queued[session.id] ?? 0)
                    }
                    .buttonStyle(RowStyle())
                    .overlay(alignment: .trailing) {
                        // The check mark of a finished agent opens what it did.
                        if session.state == .idle, session.turn.message != nil {
                            Button { onDetails(session) } label: { Color.clear.frame(width: 46, height: NotchModel.rowHeight).contentShape(Rectangle()) }
                                .buttonStyle(.plain).help("See what it did").accessibilityLabel("What \(session.project) did")
                        }
                    }
                }
            }
        } bright: { index in
            if let session = session(index) { RowText(session: session, isOpen: isOpen, isActive: true, stuck: stuck[session.id], share: shares[session.id], queued: queued[session.id] ?? 0) }
        }
    }

    private func session(_ index: Int) -> Session? {
        let index = sessions.startIndex + index
        return sessions.indices.contains(index) ? sessions[index] : nil
    }
}

private struct SessionRow: View {
    let session: Session
    let isOpen: Bool
    let isSettled: Bool
    let stuck: String?
    let share: String?
    let queued: Int

    var body: some View {
        RowText(session: session, isOpen: isOpen, isActive: false, stuck: stuck, share: share, queued: queued)
            .overlay(alignment: .trailing) { status.frame(width: 22).padding(.trailing, NotchModel.margin) }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(session.agent.name), \(session.project), \(stuck ?? session.stepText)")
            .help("Go to this session's app")
    }

    @ViewBuilder private var status: some View {
        ZStack {
            switch session.state {
            case .working:
                Orb(session: session, size: 20, isRunning: isSettled).transition(.swapIcon)
            case .needsYou:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.warn).transition(.swapIcon)
            case .idle:
                Image(systemName: session.turn.message == nil ? "checkmark" : "text.badge.checkmark").foregroundStyle(Color.good).transition(.swapIcon)
            case .running, .open:
                Circle().fill(Color.ink.opacity(0.5)).frame(width: 6, height: 6).transition(.swapIcon)
            }
        }
        .font(.system(size: 14, weight: .bold))
        .animation(isOpen ? Motion.swap : nil, value: session.state)
    }
}

/// Drawn twice, dim and bright, so both copies must lay out identically.
private struct RowText: View {
    let session: Session
    let isOpen: Bool
    let isActive: Bool
    let stuck: String?
    /// About how much of a limit it used.
    let share: String?
    /// Messages it gets once it is done.
    let queued: Int

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(session.project).font(.system(size: 13, weight: .semibold))
                Text(step).font(.system(size: 11.5))
                    .foregroundStyle(session.state == .needsYou || stuck != nil ? Color.warn : quiet)
                    .id(step)
                    .transition(.swapText)
            }
            .animation(isOpen ? Motion.swap : nil, value: step)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(detail).foregroundStyle(isActive ? Color.ink : Color.ink.opacity(0.85))
                if let tokens = session.activity.contextTokens {
                    Text(share.map { "About \($0), \(tokens / 1000)k context" } ?? "\(tokens / 1000)k tokens in context").monospacedDigit()
                        .contentTransition(.numericText()).foregroundStyle(quiet)
                }
            }
            .font(.system(size: 11))
            .layoutPriority(1)
        }
        .lineLimit(1)
        .padding(.leading, NotchModel.margin + NotchModel.logoSize + 10)
        .padding(.trailing, NotchModel.margin + 22 + 8)
        .frame(height: NotchModel.rowHeight)
    }

    private var step: String {
        let step = stuck ?? session.stepText
        return queued == 0 ? step : "\(step), \(queued) to send"
    }
    private var quiet: Color { Color.ink.opacity(isActive ? 0.95 : 0.72) }

    private var detail: String {
        [session.agent.name, session.account, session.activity.model.map(shortModel)].compactMap { $0 }.joined(separator: " · ")
    }

    /// "claude-opus-5-5" -> "opus 5.5"
    private func shortModel(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return id }
        // Skips a trailing release date, such as 20251001.
        let parts = id.components(separatedBy: "-").dropFirst().filter { $0.count < 8 }
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? parts.joined() : "\(parts[0]) \(version)"
    }
}

// MARK: - Pieces

struct Logo: View {
    let agent: Agent
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(nsImage: agent.logo).renderingMode(agent.hasWhiteLogo ? .template : .original).resizable().interpolation(.high).scaledToFit()
            .foregroundStyle(colorScheme == .dark ? .white : .black).frame(width: size, height: size)
    }
}

/// The orb's shape follows what the agent is doing.
private struct Orb: View {
    let session: Session?
    let size: CGFloat
    let isRunning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OrbView(state: state, size: size, isRunning: isRunning && !reduceMotion)
            .accessibilityHidden(true)
    }

    private var state: OrbState {
        switch session?.activity.kind ?? .thinking {
        case .thinking: .breathing
        case .searching: .searching
        case .running: .solving
        case .writing: .composing
        }
    }
}

/// Rows do not shrink: their text is drawn twice, and only one copy would.
struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12).speed(Motion.speed), value: configuration.isPressed)
    }
}

private struct SwapEffect: ViewModifier {
    let y: CGFloat, scale: CGFloat, opacity: Double
    func body(content: Content) -> some View {
        content.scaleEffect(scale).offset(y: y).opacity(opacity)
    }
}

private extension AnyTransition {
    static func swap(y: CGFloat, scale: CGFloat) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(active: SwapEffect(y: y, scale: scale, opacity: 0),
                                 identity: SwapEffect(y: 0, scale: 1, opacity: 1)),
            removal: .modifier(active: SwapEffect(y: -y, scale: scale, opacity: 0),
                               identity: SwapEffect(y: 0, scale: 1, opacity: 1)))
    }
    static var swapText: AnyTransition { swap(y: 6, scale: 1) }
    static var swapIcon: AnyTransition { swap(y: 0, scale: 0.6) }
}
