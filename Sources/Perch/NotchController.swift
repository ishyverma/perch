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
    private var isShowingMenu = false
    /// Off in the demo, which brings its own.
    var loadsSkills = true
    var onToggleClaude: () -> Void = {}
    /// Off while measuring, so a real pointer cannot change the result.
    var followsPointer = true {
        didSet { sensor.ignoresMouseEvents = !followsPointer }
    }

    private var tabWatcher: AnyCancellable?
    private let sync: Sync

    init(account: Account, defaults: UserDefaults = .standard) {
        self.account = account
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
        return actions
    }

    func update(_ sessions: [Session]) {
        let previous = Dictionary(model.sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        model.sessions = sessions
        history.note(sessions)
        model.canReplay = !history.all.isEmpty
        let crashed = updateCollision()
        let news = sessions.first {
            ($0.state == .needsYou || $0.state == .idle) && previous[$0.id] == .working
        }
        if !model.isOpen {
            if crashed, let collision = model.collision {
                peek(.crash(collision), for: 6)
            } else if let news, !isShowingCrash {
                peek(.session(news), for: 4)
            }
        }
        // Sounds play whether or not the panel is open.
        if crashed {
            Sounds.play(.warning)
        } else if let news {
            Sounds.play(news.state == .needsYou ? .needsYou(news.agent) : .finished(news.agent))
        }
        if model.mode == .peek, case .session(let shown) = model.alert,
           let current = sessions.first(where: { $0.id == shown.id }) { model.alert = .session(current) }
        layoutSensor()
    }

    func update(limits: [Limit]) {
        self.limits = limits
        refreshLanes()
        waitForResets()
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

    private func showMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, isOn: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = isOn ? .on : .off
        }
        add("Sounds", #selector(toggleSounds), isOn: Sounds.isOn)
        add("Open at Login", #selector(toggleLogin), isOn: LoginItem.isOn)
        if let connected = model.isClaudeConnected { add("Show Claude Limits", #selector(toggleClaude), isOn: connected) }
        switch account.status {
        case .noSite: break
        case .signedOut:
            menu.addItem(.separator())
            add("Sign In", #selector(signIn))
        case .signedIn(let email):
            menu.addItem(.separator())
            menu.addItem(withTitle: "Signed in as \(email)", action: nil, keyEquivalent: "")
            add("Sign Out", #selector(signOut))
        }
        menu.addItem(.separator())
        add("Quit Perch", #selector(quit))
        isShowingMenu = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        isShowingMenu = false
        closeIfOutside()
    }

    @objc private func toggleSounds() {
        Sounds.isOn.toggle()
        Sounds.play(.finished(.claude))
    }
    @objc private func toggleLogin() { close(); LoginItem.toggle() }
    @objc private func toggleClaude() { close(); onToggleClaude() }
    /// The panel keeps its place, so the next step is visible when the person looks back.
    @objc private func signIn() {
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
            guard let self, model.isOpen, holdsOpen, !isMouseInside() else { return }
            close()
        }
        recapEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 14, execute: end)
    }
    @objc private func signOut() { close(); account.signOut() }

    private func accountChanged() {
        model.account = account.status
        if account.status == .signedOut { (model.macs, model.waiting, model.team, model.syncStatus) = ([], [], nil, .off) }
        sync.now()
        refreshLanes()
        _ = updateCollision()
        layoutSensor()
    }

    @objc private func quit() { NSApp.terminate(nil) }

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

    private func refreshLanes() { model.lanes = Array(RaceLane.race(limits).prefix(NotchModel.maxLanes)) }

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
                Sounds.play(.limitBack)
                if !self.model.isOpen { self.peek(.limitBack(back), for: 5) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        nextReset = timer
    }

    /// Ticks only while something on screen depends on the time.
    private func updateTimer() {
        let isNeeded = model.isOpen || model.collision != nil
        if !isNeeded {
            minute?.invalidate()
            minute = nil
        } else if minute == nil {
            minute = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshLanes()
                    _ = self.updateCollision()
                }
            }
        }
    }

    func open() {
        guard !model.isOpen else { return }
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

    func close() {
        cancelPending()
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
        }
        tabReset?.cancel()
        tabReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: reset)
        sync.isWatched = false
        // A finished message has been seen. Waiting for the browser has not ended yet.
        if model.flow != .browser { model.flow = nil }
        model.mode = .collapsed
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
        if holdsOpen { return }
        if pending == nil {
            schedule(after: 0.2) { controller in
                if !controller.isMouseInside() { controller.close() }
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

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
