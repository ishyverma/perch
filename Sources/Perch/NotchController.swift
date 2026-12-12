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
    private var isShowingMenu = false
    /// Off in the demo, which brings its own.
    var loadsSkills = true
    var onToggleClaude: () -> Void = {}
    /// Off while measuring, so a real pointer cannot change the result.
    var followsPointer = true {
        didSet { sensor.ignoresMouseEvents = !followsPointer }
    }

    private var tabWatcher: AnyCancellable?

    override init() {
        super.init()
        setUp()
    }

    private func setUp() {
        tabWatcher = model.$tab.removeDuplicates().sink { [weak self] tab in
            if tab == .skills { self?.loadSkills() }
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
        return actions
    }

    func update(_ sessions: [Session]) {
        let previous = Dictionary(model.sessions.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        model.sessions = sessions
        let news = sessions.first {
            ($0.state == .needsYou || $0.state == .idle) && previous[$0.id] == .working
        }
        if !model.isOpen {
            if let news { peek(.session(news), for: 4) }
        }
        // Sounds play whether or not the panel is open.
        if let news { Sounds.play(news.state == .needsYou ? .needsYou(news.agent) : .finished(news.agent)) }
        if model.mode == .peek, case .session(let shown) = model.alert,
           let current = sessions.first(where: { $0.id == shown.id }) { model.alert = .session(current) }
        layoutSensor()
    }

    func update(limits: [Limit]) {
        self.limits = limits
        refreshLanes()
        waitForResets()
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

    @objc private func quit() { NSApp.terminate(nil) }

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
        let isNeeded = model.isOpen
        if !isNeeded {
            minute?.invalidate()
            minute = nil
        } else if minute == nil {
            minute = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refreshLanes()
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
        // Back to the first tab once nobody can see it slide.
        let reset = DispatchWorkItem { [weak self] in self?.model.tab = .now }
        tabReset?.cancel()
        tabReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: reset)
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
            cancelPending()
            return
        }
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
