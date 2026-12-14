import AppKit
import Combine
import SwiftUI

/// Tracks the mouse over the whole view, even when the app is in the background.
final class HoverView: NSView {
    var onEnter: () -> Void = {}
    var onExit: () -> Void = {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onEnter() }
    override func mouseExited(with event: NSEvent) { onExit() }
}

/// Lets a row react to the first click without activating the app.
final class ClickHostingView<Content: View>: NSHostingView<Content> {
    /// A click-through window still hears the pointer pass, and SwiftUI redraws for it.
    /// The closed panel covers a large area, so it must not listen.
    var hearsPointer: () -> Bool = { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseMoved(with event: NSEvent) { if hearsPointer() { super.mouseMoved(with: event) } }
    override func mouseEntered(with event: NSEvent) { if hearsPointer() { super.mouseEntered(with: event) } }
}

/// Takes the keyboard without making Perch the active app, and only when it has a use for it.
final class NotchPanel: NSPanel {
    var mayHaveKeyboard: () -> Bool = { false }
    override var canBecomeKey: Bool { mayHaveKeyboard() }
}

@MainActor
final class NotchController: NSObject {
    let model = NotchModel()
    /// Fixed at full size; only its contents animate. Click-through until open.
    private let panel = NotchController.makePanel()
    /// Small invisible window over the collapsed notch that detects hover.
    private let sensor = NotchController.makePanel()
    private var pending: DispatchWorkItem?
    private var peekEnd: DispatchWorkItem?
    private var mouseMonitors: [Any] = []
    private var settle: DispatchWorkItem?
    private var tabReset: DispatchWorkItem?
    private var limits: [Limit] = []
    private var minute: Timer?
    private var nextReset: Timer?
    private var announced: Set<String> = []
    private var dismissed: [String: Date] = [:]
    private let account: Account
    private var history = ActivityHistory()
    private var away: AwayWatcher?
    /// Set while a replay opened by itself, so the returning pointer does not close it.
    private var holdsOpen = false
    private var recapEnd: DispatchWorkItem?
    /// Ready to go on now that its limit is back. Offered once, at the next opening.
    private var offered: Session?
    private var isShowingMenu = false
    private var filter = AlertFilter()
    private var stuckWatch = StuckWatch()
    private var limitShares = LimitShares()
    private var usage: UsageLog
    /// Stopped by a limit, to go on with once it is back. Kept after the session closes.
    private var stopped: [String: Session] = [:]
    private var keyMonitor: Any?
    private lazy var shortcut = Shortcut { [weak self] in self?.toggleFromKeyboard() }
    /// Set by the app, which owns the connection to Claude.
    var onAnswer: (Approval, Approval.Answer) -> Void = { _, _ in }
    var onToggleAntigravity: () -> Void = {}
    var onToggleApprovals: () -> Void = {}
    var asksPerch: () -> Bool? = { nil }
    var takesShortcut = false { didSet { shortcut.isOn = takesShortcut && Prefs.usesShortcut } }
    /// Off in the demo, which brings its own.
    var loadsSkills = true
    var onToggleClaude: () -> Void = {}
    /// Off while measuring, so a real pointer cannot change the result.
    var followsPointer = true {
        didSet { sensor.ignoresMouseEvents = !followsPointer }
    }

    private var tabWatcher: AnyCancellable?
    private let sync: Sync

    init(account: Account, defaults: UserDefaults = .standard, usage: UsageLog = UsageLog(file: nil)) {
        self.account = account
        self.usage = usage
        sync = Sync(account: account, defaults: defaults)
        super.init()
        startSync()
        model.account = account.status
        setUp()
        account.onChange = { [weak self] in self?.accountChanged() }
        away = AwayWatcher { [weak self] left, back in self?.userReturned(left: left, back: back) }
    }

    private func setUp() {
        tabWatcher = model.$tab.removeDuplicates().sink { [weak self] tab in
            if tab == .skills { self?.loadSkills() }
            self?.sync.isWatched = tab == .macs
        }
        let host = ClickHostingView(rootView: NotchView(model: model, actions: makeActions()))
        host.sizingOptions = []
        host.hearsPointer = { [weak model] in model?.isOpen ?? false }
        panel.contentView = host
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.mayHaveKeyboard = { [weak model] in model?.isOpen ?? false }
        model.showsBird = Prefs.showsBird
        // Clicking anywhere else is done with it.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.isOpen, !self.isShowingMenu, !self.isMouseInside() else { return }
                self.close()
            }
        }

        let hover = HoverView()
        hover.onEnter = { [weak self] in
            self?.model.isHinting = true
            self?.schedule(after: 0.02) { $0.open() }
        }
        hover.onExit = { [weak self] in
            guard let self else { return }
            if !model.isOpen { cancelPending(); model.isHinting = false }
        }
        // Nearly clear: fully transparent windows do not receive the mouse.
        hover.wantsLayer = true
        hover.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
        sensor.contentView = hover

        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        host.addTrackingArea(area)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.layout() } }
        layout()
        panel.orderFrontRegardless()
        sensor.orderFrontRegardless()
    }

    private func makeActions() -> NotchActions {
        var actions = NotchActions()
        actions.select = { [weak self] session in
            TerminalJump.activate(pid: session.pid)
            self?.close()
        }
        actions.toggleClaude = { [weak self] in
            self?.close()
            self?.onToggleClaude()
        }
        actions.showMenu = { [weak self] in self?.showMenu() }
        actions.revealSkill = { [weak self] skill in
            NSWorkspace.shared.activateFileViewerSelecting([skill.file])
            self?.close()
        }
        actions.dismissCrash = { [weak self] in self?.dismissCrash() }
        actions.showRecap = { [weak self] in self?.replayToday() }
        actions.endRecap = { [weak self] in
            self?.model.tab = .now
            self?.model.showsRecap = false
        }
        actions.togglePrivate = { [weak self] session in
            guard let self else { return }
            sync.togglePrivate(session)
            model.privateAgents = sync.privateAgents
        }
        actions.signIn = { [weak self] in self?.signIn() }
        actions.toggleSharing = { [weak self] in
            guard let self else { return }
            sync.isSharing.toggle()
            model.isSharing = sync.isSharing
        }
        actions.toggleTitles = { [weak self] in
            guard let self else { return }
            sync.sharesTitles.toggle()
            model.sharesTitles = sync.sharesTitles
        }
        actions.openTeam = { [weak self] in
            self?.close()
            self?.account.openTeam()
        }
        actions.endFlow = { [weak self] in
            self?.account.cancelSignIn()
            self?.model.flow = nil
        }
        actions.shareFromWelcome = { [weak self] in
            guard let self else { return }
            sync.isSharing = true
            model.isSharing = true
            model.tab = .macs
            model.flow = nil
        }
        actions.showFinished = { [weak self] session in self?.model.card = .finished(session) }
        actions.startBest = { [weak self] in self?.chooseFolder() }
        actions.connectAntigravity = { [weak self] in self?.close(); self?.onToggleAntigravity() }
        actions.card = makeCardActions()
        return actions
    }

    private func makeCardActions() -> CardActions {
        var actions = CardActions()
        actions.answer = { [weak self] approval, answer in self?.answer(approval, answer) }
        actions.close = { [weak self] in self?.endCard() }
        actions.reply = { [weak self] session, text in self?.reply(text, to: session) }
        actions.resume = { [weak self] session in self?.resume(session) }
        actions.changeWrap = { [weak self] wrap in self?.showWrap(wrap.span, showsProject: wrap.showsProject) }
        actions.copyWrap = { [weak self] wrap in
            guard let png = WrapPicture.png(wrap) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(png, forType: .png)
            self?.model.cardNote = "Copied"
        }
        actions.saveWrap = { [weak self] wrap in
            guard let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first, let png = WrapPicture.png(wrap) else { return }
            let name = "Perch \(wrap.span.rawValue.lowercased()) \(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted)))"
            let file = folder.appendingPathComponent("\(name).png")
            do { try png.write(to: file) } catch { self?.model.cardNote = "Could not save it"; return }
            NSWorkspace.shared.activateFileViewerSelecting([file])
            self?.model.cardNote = "Saved to Downloads"
        }
        return actions
    }

    // MARK: Cards

    private func endCard() {
        if let next = model.approvals.first { model.card = .approval(next) } else { model.card = nil }
        present() // The panel may have shrunk away from the pointer.
    }

    func asked(_ approval: Approval) {
        model.approvals.append(approval)
        if model.isOpen {
            // Whatever is being read or typed is not interrupted. Closing it brings this up.
            if model.card == nil, model.flow == nil, !model.showsRecap, model.tab == .now { model.card = .approval(approval) }
        } else if Prefs.alerts != .off, !Prefs.muted.contains(.claude) {
            peek(.approval(approval), for: 8)
        }
        if Prefs.alerts != .off, !Prefs.muted.contains(.claude) { Sounds.play(.needsYou(.claude)) }
        layoutSensor()
    }

    /// Answered in the terminal, or its session ended.
    func withdrawn(_ id: UUID) {
        model.approvals.removeAll { $0.id == id }
        if case .approval(let shown) = model.card, shown.id == id { endCard() }
        if case .approval(let shown) = model.alert, shown.id == id, model.mode == .peek { model.mode = .collapsed }
        layoutSensor()
    }

    private func answer(_ approval: Approval, _ answer: Approval.Answer) {
        onAnswer(approval, answer)
        model.approvals.removeAll { $0.id == approval.id }
        if answer == .terminal {
            if let session = model.sessions.first(where: { $0.sessionId == approval.sessionId }) { TerminalJump.activate(pid: session.pid) }
            close()
        } else if model.approvals.isEmpty {
            close()
        } else {
            endCard()
        }
    }

    private func reply(_ text: String, to session: Session) {
        guard let now = model.sessions.first(where: { $0.id == session.id }) else { model.cardNote = "This session has closed"; return }
        // What it is asking may have changed since the card opened, and this would answer it.
        guard now.state == .idle else { model.cardNote = "It is busy. Open it to reply"; return }
        Task {
            switch await TerminalReply.send(text, to: now) {
            case .sent: model.cardNote = "Sent"
            case .copied: model.cardNote = "Copied. Paste it there with ⌘V"
            }
        }
    }

    private func resume(_ session: Session) {
        stopped[session.id] = nil
        if let open = model.sessions.first(where: { $0.id == session.id }) {
            model.card = .finished(open)
            return reply("continue", to: open)
        }
        guard let folder = session.folder else { return }
        start(session.agent, account: session.account, in: folder, resuming: session.resumeId ?? session.sessionId)
    }

    private func start(_ agent: Agent, account: String?, in folder: String, resuming id: String? = nil) {
        close()
        do { try Launcher.start(agent, account: account, in: folder, resuming: id) } catch { NSAlert(error: error).runModal() }
    }

    private func chooseFolder() {
        guard let best = model.best else { return }
        let settings = SettingsMenu()
        settings.label("Start \(best.name) in")
        for folder in Prefs.recentFolders where FileManager.default.fileExists(atPath: folder) {
            settings.add((folder as NSString).abbreviatingWithTildeInPath) { [weak self] in self?.start(best.agent, account: best.account, in: folder) }
        }
        settings.line()
        settings.add("Other Folder…") { [weak self] in
            self?.close()
            let picker = NSOpenPanel()
            (picker.canChooseDirectories, picker.canChooseFiles) = (true, false)
            NSApp.activate()
            guard picker.runModal() == .OK, let folder = picker.url?.path else { return }
            self?.start(best.agent, account: best.account, in: folder)
        }
        show(settings)
    }

    private func showWrap(_ span: Wrap.Span, showsProject: Bool = false) {
        model.card = .wrap(Wrap(span: span, usage: usage.total(days: span == .day ? 1 : 7), showsProject: showsProject))
        present()
    }

    func saveUsage() { usage.save() }

    // MARK: Keyboard

    func toggleFromKeyboard() {
        if model.isOpen { return close() }
        open()
        holdsOpen = true
        panel.makeKey()
        if model.card == nil, !model.sessions.isEmpty { model.selectedRow = 0 }
    }

    /// True when the key was used.
    private func handle(_ event: NSEvent) -> Bool {
        guard model.isOpen, panel.isKeyWindow else { return false }
        let isCommand = event.modifierFlags.contains(.command)
        if event.keyCode == 53 { // Escape
            if case .approval = model.card { close() } else if model.card != nil { endCard() } else { close() }
            return true
        }
        if case .approval(let approval) = model.card {
            guard isCommand, !event.isARepeat else { return false }
            if event.keyCode == 36 { answer(approval, .allow); return true }
            if event.keyCode == 51 { answer(approval, .deny); return true }
            return false
        }
        guard model.card == nil, model.flow == nil, !model.showsRecap, model.tab == .now, !model.rows.isEmpty else { return false }
        let last = model.rows.count - 1, row = min(model.selectedRow ?? -1, last)
        switch event.keyCode {
        case 125: model.selectedRow = min(row + 1, last)
        case 126: model.selectedRow = max(row - 1, 0)
        case 124: // Right: what a finished agent did.
            guard row >= 0, model.rows[row].turn.message != nil, model.rows[row].state == .idle else { return false }
            model.card = .finished(model.rows[row])
        case 36:
            guard row >= 0 else { return false }
            TerminalJump.activate(pid: model.rows[row].pid)
            close()
        default: return false
        }
        return true
    }

    // MARK: News

    /// Agents that stopped because of a limit, and what each one has used.
    private func noteLimits(_ sessions: [Session], previous: [String: SessionState]) {
        limitShares.note(sessions)
        for session in sessions {
            if session.state == .working { stopped[session.id] = nil }
            let isOut = limits.contains { $0.agent == session.agent && $0.account == session.account && $0.used >= 0.995 && $0.resetsAt > Date() }
            let justStopped = session.state == .idle && previous[session.id] == .working
            if session.turn.hitLimit && session.state == .idle || (session.agent == .codex && justStopped && isOut) { stopped[session.id] = session }
        }
        if stopped.count > 20 { stopped = [:] }
        refreshShares()
    }

    private func refreshShares() {
        let shares = model.sessions.reduce(into: [String: String]()) { all, session in
            guard let (share, limit) = limitShares.biggest(for: session) else { return }
            let window = limit.window < 86_400 ? "\(Int((limit.window / 3600).rounded()))h" : "\(Int((limit.window / 86_400).rounded()))d"
            all[session.id] = "\(Int((share * 100).rounded()))% of \(window)"
        }
        if model.shares != shares { model.shares = shares }
    }

    private func updateStuck() {
        let found = StuckWatch.find(in: model.sessions)
        if model.stuck != found { model.stuck = found }
        for session in stuckWatch.news(in: model.sessions) {
            guard filter.allows(session, level: Prefs.alerts, muted: Prefs.muted), let reason = found[session.id] else { continue }
            Sounds.play(.warning)
            if !model.isOpen, !isShowingCrash { peek(.stuck(session, reason), for: 6) }
        }
    }

    private func refreshMainAgent() {
        let agent = Prefs.mainAgent ?? usage.mostUsed() ?? .claude
        if model.mainAgent != agent { model.mainAgent = agent }
    }

    func update(_ sessions: [Session]) {
        let previous = Dictionary(model.sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        model.sessions = sessions
        history.note(sessions)
        usage.note(sessions)
        noteFolders(sessions)
        noteLimits(sessions, previous: previous)
        updateStuck()
        model.canReplay = !history.all.isEmpty
        let crashed = updateCollision()
        let news = sessions.first { session in
            (session.state == .needsYou || session.state == .idle) && previous[session.id] == .working
                // The request itself has its own alert, with the command in it.
                && !(session.state == .needsYou && model.approvals.contains { $0.sessionId == session.sessionId })
                && filter.allows(session, level: Prefs.alerts, muted: Prefs.muted)
        }
        if !model.isOpen {
            if crashed, Prefs.alerts != .off, let collision = model.collision {
                peek(.crash(collision), for: 6)
            } else if let news, !isShowingCrash {
                peek(.session(news), for: 4)
            }
        }
        // Sounds play whether or not the panel is open.
        if crashed {
            if Prefs.alerts != .off { Sounds.play(.warning) }
        } else if let news {
            Sounds.play(news.state == .needsYou ? .needsYou(news.agent) : .finished(news.agent))
        }
        if model.mode == .peek, case .session(let shown) = model.alert,
           let current = sessions.first(where: { $0.id == shown.id }) { model.alert = .session(current) }
        layoutSensor()
    }

    func update(limits: [Limit]) {
        self.limits = limits
        limitShares.note(limits, sessions: model.sessions)
        refreshShares()
        refreshLanes()
        waitForResets()
    }

    private func noteFolders(_ sessions: [Session]) {
        let folders = sessions.sorted { $0.startedAt > $1.startedAt }.compactMap(\.folder)
        guard usage.isKept, let newest = folders.first else { return }
        let known = Prefs.recentFolders
        // A folder already listed keeps its place, so nothing is written on every step.
        let fresh = folders.filter { !known.contains($0) }
        if !fresh.isEmpty { Prefs.recentFolders = [newest] + (fresh + known).filter { $0 != newest } }
    }

    private func userReturned(left: Date, back: Date) {
        guard let recap = history.recap(from: left, to: back, others: otherMacs) else { return }
        play(recap)
    }

    /// Opens by itself, plays, and closes unless the pointer is on it.
    func play(_ recap: Recap) {
        close()
        model.recap = recap
        model.showsRecap = true
        holdsOpen = true
        open()
        let end = DispatchWorkItem { [weak self] in
            guard let self, model.isOpen, holdsOpen else { return }
            holdsOpen = false
            if !isMouseInside() { close() }
        }
        recapEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + RecapView.duration + 6, execute: end)
    }

    private var otherMacs: [ActivityHistory.Record] { model.macs.filter { !$0.isThis }.flatMap(\.records) }

    /// Everything since midnight, on every Mac shown. The panel is already open, so only its content changes.
    private func replayToday() {
        let now = Date(), midnight = Calendar.current.startOfDay(for: now), records = history.all + otherMacs
        // Starts at the first activity, so the timeline is not mostly empty.
        let first = records.flatMap(\.changes).filter { $0.at >= midnight && $0.state == .working }.map(\.at).min() ?? midnight
        guard var recap = history.recap(from: min(first, now.addingTimeInterval(-60)), to: now, others: otherMacs) else { return }
        recap.title = "Today"
        model.recap = recap
        model.isSettled = false
        model.showsRecap = true
        let settled = DispatchWorkItem { [weak self] in self?.model.isSettled = true }
        settle = settled
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: settled)
        present() // The replay can be shorter than the panel was, which would leave the pointer outside.
    }

    private func startSync() {
        model.isSharing = sync.isSharing
        model.sharesTitles = sync.sharesTitles
        model.privateAgents = sync.privateAgents
        sync.records = { [weak self] in self?.history.all ?? [] }
        sync.onChange = { [weak self] status, team, macs, waiting in
            guard let self else { return }
            if model.syncStatus != status { model.syncStatus = status }
            if model.team != team { model.team = team }
            // One failed request should not empty the list.
            if status != .offline, model.macs != macs { model.macs = macs }
            if status != .offline, model.waiting != waiting { model.waiting = waiting }
        }
        sync.start()
    }

    /// Fresh each time the tab opens, since skills change while agents work.
    private func loadSkills() {
        guard loadsSkills else { return }
        let sessions = model.sessions
        DispatchQueue.global(qos: .userInitiated).async {
            let skills = SkillLibrary.load(sessions: sessions)
            DispatchQueue.main.async { [weak self] in if self?.model.skills != skills { self?.model.skills = skills } }
        }
    }

    private func show(_ settings: SettingsMenu) {
        isShowingMenu = true
        settings.menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        isShowingMenu = false
        closeIfOutside()
    }

    private func showMenu() {
        let settings = SettingsMenu()
        settings.submenu("Limits First") {
            let auto = usage.mostUsed() ?? .claude
            settings.add("Most Used (\(auto.name))", isOn: Prefs.mainAgent == nil) { [weak self] in self?.setMainAgent(nil) }
            settings.line()
            for agent in [Agent.claude, .codex, .antigravity] {
                settings.add(agent.name, isOn: Prefs.mainAgent == agent) { [weak self] in self?.setMainAgent(agent) }
            }
            settings.line()
            settings.label("Other agents do not share their limits")
        }
        if let connected = model.isClaudeConnected { settings.add("Show Claude Limits", isOn: connected) { [weak self] in self?.close(); self?.onToggleClaude() } }
        if let connected = model.isAntigravityConnected { settings.add("Show Antigravity Limits", isOn: connected) { [weak self] in self?.close(); self?.onToggleAntigravity() } }
        if let asks = asksPerch() { settings.add("Allow or Deny from the Notch", isOn: asks) { [weak self] in self?.close(); self?.onToggleApprovals() } }
        settings.line()
        settings.submenu("Alerts") {
            for level in Prefs.Alerts.allCases { settings.add(level.name, isOn: Prefs.alerts == level) { Prefs.alerts = level } }
            settings.line()
            settings.label("From")
            let used = Set(model.sessions.map(\.agent)).union(Prefs.muted).union([.claude, .codex, .antigravity])
            for agent in Agent.allCases where used.contains(agent) {
                settings.add(agent.name, isOn: !Prefs.muted.contains(agent)) { Prefs.muted.formSymmetricDifference([agent]) }
            }
        }
        settings.add("Sounds", isOn: Sounds.isOn) {
            Sounds.isOn.toggle()
            Sounds.play(.finished(.claude))
        }
        settings.add("Bird", isOn: Prefs.showsBird) { [weak self] in
            Prefs.showsBird.toggle()
            self?.model.showsBird = Prefs.showsBird
        }
        settings.add("Open with \(Shortcut.name)", isOn: Prefs.usesShortcut) { [weak self] in
            Prefs.usesShortcut.toggle()
            self?.shortcut.isOn = Prefs.usesShortcut
        }
        settings.add("Open at Login", isOn: LoginItem.isOn) { [weak self] in self?.close(); LoginItem.toggle() }
        settings.line()
        settings.add("Share My Day…") { [weak self] in self?.showWrap(.day) }
        settings.add("Share My Week…") { [weak self] in self?.showWrap(.week) }
        switch account.status {
        case .noSite: break
        case .signedOut:
            settings.line()
            settings.add("Sign In") { [weak self] in self?.signIn() }
        case .signedIn(let email):
            settings.line()
            settings.label("Signed in as \(email)")
            settings.add("Sign Out") { [weak self] in self?.close(); self?.account.signOut() }
        }
        settings.line()
        settings.add("Quit Perch") { NSApp.terminate(nil) }
        show(settings)
    }

    private func setMainAgent(_ agent: Agent?) {
        Prefs.mainAgent = agent
        refreshLanes()
    }

    /// The panel keeps its place, so the next step is visible when the person looks back.
    private func signIn() {
        model.flow = .browser
        present() // The step is shorter than the panel, so the pointer may now be outside.
        account.signIn()
    }

    /// The browser is done. Open the notch by itself with the next step in it.
    func arrived(_ url: URL) async {
        switch await account.handle(url) {
        case .failed(let reason): model.flow = .failed(reason)
        case .refresh: break
        case .signedIn:
            await sync.sync(asking: true) // learns which team this is
            guard case .signedIn(let email) = account.status else { return }
            model.flow = sync.isSharing ? nil : .welcome(email: email, team: model.team)
            if sync.isSharing { model.tab = .macs }
            Sounds.play(.limitBack)
        }
        present()
    }

    /// Opens without the pointer, and closes after a while if nobody comes.
    private func present() {
        holdsOpen = true
        open()
        recapEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in
            guard let self, model.isOpen, holdsOpen, !isMouseInside(), !panel.isKeyWindow else { return }
            close()
        }
        recapEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 14, execute: end)
    }

    private func accountChanged() {
        model.account = account.status
        if account.status == .signedOut { (model.macs, model.waiting, model.team, model.syncStatus) = ([], [], nil, .off) }
        sync.now()
        refreshLanes()
        _ = updateCollision()
        layoutSensor()
    }

    private var isShowingCrash: Bool {
        if model.mode == .peek, case .crash = model.alert { true } else { false }
    }

    /// True when there is a crash the user has not been told about.
    private func updateCollision() -> Bool {
        let now = Date()
        dismissed = dismissed.filter { now.timeIntervalSince($0.value) < 30 * 60 }
        let current = Collision.find(in: model.sessions, now: now)
        model.collision = current.first { dismissed[$0.id] == nil }
        announced.formIntersection(current.map(\.id))
        updateTimer()
        guard let collision = model.collision else { return false }
        return announced.insert(collision.id).inserted
    }

    /// Hides this pair and file for 30 minutes.
    private func dismissCrash() {
        if let collision = model.collision { dismissed[collision.id] = Date() }
        _ = updateCollision()
    }

    private func refreshLanes() {
        refreshMainAgent()
        let lanes = RaceLane.race(limits, first: model.mainAgent, count: NotchModel.maxLanes)
        if model.lanes != lanes { model.lanes = lanes }
        let best = BestAccount.find(in: limits)
        if model.best != best { model.best = best }
    }

    /// Wakes once for the next reset, refills that lane, and says so if it had run out.
    private func waitForResets() {
        nextReset?.invalidate()
        let now = Date()
        guard let next = limits.map(\.resetsAt).filter({ $0 > now }).min() else { return }
        let timer = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let back = self.limits.first { $0.used >= 0.9 && abs($0.resetsAt.timeIntervalSince(next)) < 2 }
                self.refreshLanes()
                self.waitForResets()
                guard let back else { return }
                guard Prefs.alerts != .off, !Prefs.muted.contains(back.agent) else { return }
                Sounds.play(.limitBack)
                let now = Date()
                // Another limit on the same plan may still be used up.
                let isOut = self.limits.contains { $0.agent == back.agent && $0.account == back.account && $0.used >= 0.995 && $0.resetsAt > now }
                let waiting = self.stopped.values.filter { $0.agent == back.agent && $0.account == back.account }.max { $0.startedAt < $1.startedAt }
                if !self.model.isOpen { self.peek(.limitBack(back), for: waiting == nil ? 5 : 12) }
                self.offered = isOut ? nil : waiting
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        nextReset = timer
    }

    /// Ticks only while something on screen depends on the time.
    private func updateTimer() {
        let isNeeded = model.isOpen || model.collision != nil || model.sessions.contains { $0.state == .working && $0.lastEventAt != nil }
        if !isNeeded {
            minute?.invalidate()
            minute = nil
        } else if minute == nil {
            minute = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.model.isOpen { self.refreshLanes() }
                    self.updateStuck()
                    _ = self.updateCollision()
                }
            }
            minute?.tolerance = 5
        }
    }

    func open() {
        guard !model.isOpen else { return }
        model.card = firstCard()
        peekEnd?.cancel()
        // Closed a moment ago on another tab.
        tabReset?.cancel()
        if model.tab != .now { model.tab = .now }
        sync.isWatched = model.tab == .macs
        refreshLanes()
        // Sees the mouse over other apps too, so a fast exit is never missed.
        // Together the two monitors hear every move, whichever app macOS sends it to.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .scrollWheel]
        mouseMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in MainActor.assumeIsolated { self?.closeIfOutside() } },
            NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
                MainActor.assumeIsolated { self?.closeIfOutside() }
                return event
            },
        ].compactMap { $0 }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
        panel.ignoresMouseEvents = false
        sensor.ignoresMouseEvents = true
        model.mode = .open
        updateTimer()
        let settled = DispatchWorkItem { [weak self] in
            self?.model.isSettled = true
            if self?.model.skills == nil { self?.loadSkills() }
        }
        settle = settled
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: settled)
        // A light tap on the trackpad, on the same frame as the motion.
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// What the person most likely came for: a question first, then whatever the drop just said.
    private func firstCard() -> Card? {
        defer { offered = nil }
        if let approval = model.approvals.first { return .approval(approval) }
        if let offered { return .resume(offered) }
        if model.mode == .peek, case .session(let shown) = model.alert, shown.state == .idle,
           let session = model.sessions.first(where: { $0.id == shown.id }), session.state == .idle, session.turn.message != nil { return .finished(session) }
        return nil
    }

    func close() {
        guard model.isOpen else { return cancelPending() }
        cancelPending()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.selectedRow = nil
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
        Pointer.shared.location = nil
        panel.ignoresMouseEvents = true
        sensor.ignoresMouseEvents = !followsPointer
        settle?.cancel()
        model.isSettled = false
        model.isHinting = false
        holdsOpen = false
        recapEnd?.cancel()
        model.showsRecap = false
        // Back to the first tab once nobody can see it slide.
        let reset = DispatchWorkItem { [weak self] in
            self?.model.tab = .now
            self?.model.resetHeights()
            self?.model.card = nil
        }
        tabReset?.cancel()
        tabReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: reset)
        sync.isWatched = false
        // A finished message has been seen. Waiting for the browser has not ended yet.
        if model.flow != .browser { model.flow = nil }
        model.mode = .collapsed
        if panel.isKeyWindow {
            // Ordering out is the one way to hand the keyboard back to the app in use.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        updateTimer()
        layoutSensor()
    }

    private func peek(_ alert: Alert, for seconds: TimeInterval) {
        model.alert = alert
        model.mode = .peek
        peekEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !model.isOpen else { return }
            model.mode = .collapsed
            layoutSensor()
        }
        peekEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping (NotchController) -> Void) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pending = nil
            action(self)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // Tracking-area callbacks for the open panel.
    @objc func mouseEntered(_ event: NSEvent) { if model.isOpen { closeIfOutside() } }
    @objc func mouseMoved(_ event: NSEvent) { if model.isOpen { closeIfOutside() } }
    @objc func mouseExited(_ event: NSEvent) { if model.isOpen { closeIfOutside() } }

    /// Menu bar space beside the neck counts as outside.
    private func isMouseInside() -> Bool {
        let mouse = NSEvent.mouseLocation
        let x = abs(mouse.x - panel.frame.midX)
        let y = panel.frame.maxY - mouse.y
        // One extra point: at the very top edge the mouse sits on the boundary.
        let width = y < model.notch.height ? model.notch.width : model.size.width
        return x <= width / 2 + 1 && y >= -1 && y <= model.size.height + 1
    }

    private func closeIfOutside() {
        guard followsPointer, !isShowingMenu else { return }
        let isInside = isMouseInside()
        // Clicks outside the drawn shape go to whatever is underneath, such as a menu.
        // Set only on a change, because every set makes the window forget the pointer.
        if panel.ignoresMouseEvents == isInside { panel.ignoresMouseEvents = !isInside }
        let mouse = NSEvent.mouseLocation
        Pointer.shared.location = isInside ? CGPoint(x: mouse.x - panel.frame.minX, y: panel.frame.maxY - mouse.y) : nil
        if isInside {
            // Once the pointer arrives, the panel behaves as usual.
            holdsOpen = false
            cancelPending()
            return
        }
        // Typing, or using the arrow keys: the pointer has no say.
        if holdsOpen || panel.isKeyWindow { return }
        if pending == nil {
            schedule(after: 0.2) { controller in
                if !controller.isMouseInside(), !controller.panel.isKeyWindow { controller.close() }
            }
        }
    }

    private func layout() {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
        guard let screen else { return }
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            model.notch = CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
            model.hasNotch = true
        } else {
            model.notch = CGSize(width: 120, height: max(24, screen.frame.maxY - screen.visibleFrame.maxY))
            model.hasNotch = false
        }
        let size = NotchModel.canvas
        panel.setFrame(NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
        layoutSensor()
    }

    private func layoutSensor() {
        guard !model.isOpen else { return }
        let size = model.collapsedSize
        var frame = NSRect(x: panel.frame.midX - size.width / 2, y: panel.frame.maxY - size.height,
                           width: size.width, height: size.height)
        if model.mode == .peek {
            let extra = Droplet.gap + NotchModel.dropletSize.height
            frame.origin.y -= extra
            frame.size.height += extra
        }
        sensor.setFrame(frame, display: true)
    }

    private static func makePanel() -> NotchPanel {
        let panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }
}
