import AppKit

let arguments = CommandLine.arguments

if arguments.contains("--version") {
    let info = Bundle.main.infoDictionary ?? [:]
    print("Perch \(info["CFBundleShortVersionString"] ?? "unknown") (\(info["CFBundleVersion"] ?? "unknown"))")
    exit(0)
}

if arguments.contains("--dump") {
    let start = Date()
    let sessions = ClaudeSource(onChange: { _ in }).snapshot() + TerminalAgentSource(onChange: { _ in }).snapshot()
        + AppAgentSource(onChange: { _ in }).snapshot()
    for s in sessions {
        let app = TerminalJump.owningApp(of: s.pid)?.localizedName ?? "no app found"
        print("\(s.agent.name) | \(s.project) | \(s.state) | \(s.stepText) | \(s.activity.model ?? "-") | \(s.activity.contextTokens ?? 0) tokens | \(app)")
    }
    for crash in Collision.find(in: sessions) { print("CRASH: \(crash.who) are both editing \(crash.path)") }
    print(String(format: "%d session(s) read in %.1f ms", sessions.count, Date().timeIntervalSince(start) * 1000))
    exit(0)
}

if arguments.contains("--skills") {
    let start = Date(), skills = SkillLibrary.load(sessions: ClaudeSource(onChange: { _ in }).snapshot())
    for skill in skills { print("\(skill.agent.name) | \(skill.source) | \(skill.name) | \(skill.detail.prefix(60))") }
    print(String(format: "%d skills read in %.0f ms", skills.count, Date().timeIntervalSince(start) * 1000))
    exit(0)
}

// Every companion and mood for the website: one row each, 18 drawings wide.
if let flag = arguments.firstIndex(of: "--pets"), arguments.count > flag + 1 {
    MainActor.assumeIsolated {
        let pets = Pet.allCases.filter { $0 != .nobody }
        let sheet = CGContext(data: nil, width: 18 * Bird.width, height: pets.count * Bird.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (row, pet) in pets.enumerated() {
            let frames = [BirdView.Mood.working, .asleep, .panicking].flatMap { Bird.loop($0, of: pet).0 }
            for (column, frame) in frames.enumerated() { sheet.draw(frame, in: CGRect(x: column * Bird.width, y: (pets.count - 1 - row) * Bird.height, width: Bird.width, height: Bird.height)) }
        }
        try? NSBitmapImageRep(cgImage: sheet.makeImage()!).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[flag + 1]))
    }
    exit(0)
}

func ask(_ agents: [(String, () -> LimitAsker.Answer)]) {
    for (name, ask) in agents {
        let start = Date(), answer = ask()
        print(String(format: "%@ answered in %.1f s", name, Date().timeIntervalSince(start)))
        if case .limits(let limits) = answer { for limit in limits { print("  \(limit.name): \(RaceText.summary(RaceLane(limit)))") } } else { print("  \(answer)") }
    }
}

if arguments.contains("--codex-limits") {
    ask([("Codex", CodexLimits.ask)])
    exit(0)
}

// What each agent answers, and how long it takes.
if arguments.contains("--limits") {
    ask([("Claude", ClaudeLimits.ask), ("Codex", CodexLimits.ask), ("Antigravity", AntigravityLimits.ask)])
    exit(0)
}

if arguments.contains("--connect-claude") || arguments.contains("--disconnect-claude") {
    do {
        let message = try ClaudeSetup.run(connect: arguments.contains("--connect-claude"))
        print(message)
        exit(0)
    } catch {
        print(error.localizedDescription)
        exit(1)
    }
}

if let flag = arguments.firstIndex(of: "--sign-in-test"), arguments.count > flag + 1 {
    MainActor.assumeIsolated { SignInTest.run(folder: URL(fileURLWithPath: arguments[flag + 1])) }
}

if let flag = arguments.firstIndex(of: "--answer-test"), arguments.count > flag + 2 {
    AnswerTest.run(socket: arguments[flag + 1], answer: arguments[flag + 2])
}

if let flag = arguments.firstIndex(of: "--reply-test"), arguments.count > flag + 2, let pid = pid_t(arguments[flag + 1]) {
    let session = Session(pid: pid, agent: .claude, sessionId: "", project: "", state: .idle, startedAt: Date()), text = arguments[flag + 2]
    Task {
        switch text {
        case "--escape": print(await TerminalReply.stop(session))
        case "--focus": await TerminalReply.focus(pid)
        default: print(await TerminalReply.send(text, to: session, fallsBack: false))
        }
        exit(0)
    }
    dispatchMain()
}


if let flag = arguments.firstIndex(of: "--snapshot"), arguments.count > flag + 1 {
    let folder = URL(fileURLWithPath: arguments[flag + 1])
    MainActor.assumeIsolated { Snapshot.write(to: folder) }
    exit(0)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: NotchController!
    /// The demo shows everything, so it runs as a build with nothing locked.
    private let account = arguments.contains { $0.hasPrefix("--demo") } ? Account(site: nil, key: nil) : Account()
    private var claude: ClaudeSource!
    private var terminals: TerminalAgentSource!
    private var apps: AppAgentSource!
    private var appSessions: [Session] = []
    private var claudeSessions: [Session] = []
    private var terminalSessions: [Session] = []
    private var demo: Demo?
    private var limits = LimitBook()
    private let store = LimitStore.standard
    private var askers: [Agent: LimitAsker] = [:]
    private var antigravity: AntigravitySource!
    private var antigravityReports: [AntigravitySource.Report] = []
    private var approvals: ApprovalServer?
    private var bench: Bench?
    private var tabBench: TabBench?

    /// Opening Perch again shows the panel, since there is no window or Dock icon to click.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        controller.open()
        return false
    }

    /// The browser comes back here after sign-in.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        Task { await controller.arrived(url) }
    }

    private func quitOlderCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where app != .current { app.terminate() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOlderCopies()
        let isTest = arguments.contains("--toggle-test")
        controller = NotchController(account: account, defaults: isTest ? UserDefaults(suiteName: "perch.test")! : .standard,
                                     usage: UsageLog(file: arguments.contains { $0.hasPrefix("--") && $0 != "--open" } ? nil : UsageLog.defaultFile))
        account.start()
        if arguments.contains("--demo-still") {
            controller.followsPointer = false
            controller.update(Demo.sessions(beat: 0))
        } else if arguments.contains("--cpu-test") || arguments.contains("--card-test") || arguments.contains("--bird-demo") || arguments.contains("--blink-test") || arguments.contains("--type-test") {
            // Brings its own sessions, so nothing else can change the result.
        } else if arguments.contains("--demo") || arguments.contains("--demo-away") {
            controller.loadsSkills = false
            controller.model.skills = Demo.skills
            demo = Demo(controller)
        } else {
            startSources()
        }

        if arguments.contains("--demo-away") { controller.play(Demo.recap()) }
        if arguments.contains("--glass-test") { GlassTest.run(controller, to: URL(fileURLWithPath: arguments.last!)) }
        if arguments.contains("--cpu-test") { CPUTest.run(controller) }
        if arguments.contains("--toggle-test") { ToggleTest.run(controller, to: URL(fileURLWithPath: arguments.last!)) }
        if arguments.contains("--away-test") { AwayTest.run(controller) }
        if arguments.contains("--bird-demo") { BirdDemo.run(controller) }
        if arguments.contains("--type-test") { TypeTest.run(controller, to: arguments.last.map { URL(fileURLWithPath: $0) }) }
        if arguments.contains("--blink-test") { BlinkTest.run(controller) }
        if arguments.contains("--card-test") { CardTest.run(controller) }
        if arguments.contains("--hover-test") { HoverTest.run(controller) }
        if arguments.contains("--tab-stress") { TabStress.run(controller) }
        if arguments.contains("--tab-bench") {
            tabBench = TabBench(controller)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.tabBench?.run() }
        }
        if arguments.contains("--bench") {
            bench = Bench(controller)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.bench?.run() }
        }
        let isFirstLaunch = !UserDefaults.standard.bool(forKey: "hasLaunched")
        UserDefaults.standard.set(true, forKey: "hasLaunched")
        if isFirstLaunch || arguments.contains("--open") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.controller.open() }
        }
    }

    private func startSources() {
        claude = ClaudeSource(onChange: { [weak self] sessions in
            MainActor.assumeIsolated { self?.claudeSessions = sessions; self?.publish() }
        }, onLimits: { [weak self] limits in
            MainActor.assumeIsolated { self?.note(limits, isWhole: false) }
        })
        terminals = TerminalAgentSource(onChange: { [weak self] sessions in
            MainActor.assumeIsolated { self?.terminalSessions = sessions; self?.publish() }
        }, onLimits: { [weak self] limits in
            MainActor.assumeIsolated { self?.note(limits, isWhole: true) }
        })
        controller.model.isClaudeConnected = ClaudeSetup.isConnected
        controller.onToggleClaude = { [weak self] in self?.toggleClaude() }
        apps = AppAgentSource(onLimits: { [weak self] limits in
            MainActor.assumeIsolated { self?.note(limits, isWhole: true) }
        }, onChange: { [weak self] sessions in
            MainActor.assumeIsolated { self?.appSessions = sessions; self?.publish() }
        })
        antigravity = AntigravitySource { [weak self] reports, limits in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.antigravityReports = reports
                self.publish()
                self.note(limits, isWhole: false)
            }
        }
        controller.model.isAntigravityConnected = ClaudeSetup.isAntigravityConnected
        controller.onToggleAntigravity = { [weak self] in self?.toggleAntigravity() }
        if controller.model.isAntigravityConnected == true { antigravity.start() }
        startLimits()
        controller.asksPerch = { ClaudeSetup.asksPerch }
        controller.onToggleApprovals = { [weak self] in self?.toggleApprovals() }
        controller.onAnswer = { [weak self] approval, answer in self?.approvals?.answer(approval.id, answer) }
        controller.takesShortcut = true
        if ClaudeSetup.asksPerch == true { listen() }
        claude.start()
        terminals.start()
        apps.start()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.claude.refresh(); self?.askLimits(nil, olderThan: 60) } }
        controller.refreshFolders()
    }

    // MARK: Limits

    /// What they were last time at once, then what they are now.
    private func startLimits() {
        let saved = store.load().filter { limit in
            switch limit.agent {
            case .claude: !ClaudeSetup.connectedFolders.isEmpty
            case .antigravity: ClaudeSetup.isAntigravityConnected == true
            default: true
            }
        }
        limits.note(saved, isWhole: false)
        controller.update(limits: limits.all)
        let questions: [(Agent, @Sendable () -> LimitAsker.Answer)] = [(.claude, { ClaudeLimits.ask() }), (.codex, { CodexLimits.ask() }), (.antigravity, { AntigravityLimits.ask() })]
        for (agent, ask) in questions {
            askers[agent] = LimitAsker(ask: ask) { [weak self] answer in self?.heard(answer, from: agent) }
        }
        controller.onAskLimits = { [weak self] agent, age in self?.askLimits(agent, olderThan: age) }
        askLimits(nil, olderThan: 0)
    }

    /// Claude and Antigravity are only asked once the person has connected them.
    private func isAllowed(_ agent: Agent) -> Bool {
        switch agent {
        // With several accounts, one can be connected without the others. Those not connected are not asked.
        case .claude: controller.model.isClaudeConnected != nil
        case .antigravity: controller.model.isAntigravityConnected == true
        default: true
        }
    }

    private func askLimits(_ agent: Agent?, olderThan age: TimeInterval) {
        for (name, asker) in askers where (agent == nil || agent == name) && isAllowed(name) { asker.refresh(olderThan: age) }
    }

    private func heard(_ answer: LimitAsker.Answer, from agent: Agent) {
        // Turned off while it was thinking.
        guard isAllowed(agent), agent != .claude || !ClaudeSetup.connectedFolders.isEmpty else { return }
        if case .limits(let found) = answer { note(found, isWhole: true) }
        if controller.model.answers[agent] != answer { controller.model.answers[agent] = answer }
    }

    private func note(_ new: [Limit], isWhole: Bool) {
        let before = limits
        limits.note(new, isWhole: isWhole)
        if limits != before { publishLimits() }
    }

    private func forget(_ agent: Agent) {
        limits.forget(agent)
        controller.model.answers[agent] = nil
        publishLimits()
    }

    private func toggleClaude() {
        let connect = !(ClaudeSetup.isConnected ?? true)
        guard ClaudeSetup.confirm(connect: connect) else { return }
        do {
            _ = try ClaudeSetup.run(connect: connect)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
        controller.model.isClaudeConnected = ClaudeSetup.isConnected
        if ClaudeSetup.isConnected == true {
            controller.model.answers[.claude] = nil
            askLimits(.claude, olderThan: 0)
            controller.open()
        } else { forget(.claude) }
    }

    private func listen() {
        guard approvals == nil else { return }
        approvals = ApprovalServer(onAsk: { [weak self] approval in
            MainActor.assumeIsolated { self?.controller.asked(approval) }
        }, onGone: { [weak self] id in
            MainActor.assumeIsolated { self?.controller.withdrawn(id) }
        })
        approvals?.start()
    }

    private func toggleApprovals() {
        let turnOn = !(ClaudeSetup.asksPerch ?? true)
        guard !turnOn || ClaudeSetup.confirmApprovals() else { return }
        do { try ClaudeSetup.setApprovals(turnOn) } catch { NSAlert(error: error).runModal() }
        if ClaudeSetup.asksPerch == true { listen() } else { approvals?.stop(); approvals = nil }
    }

    private func toggleAntigravity() {
        let connect = !(ClaudeSetup.isAntigravityConnected ?? true)
        guard !connect || ClaudeSetup.confirmAntigravity() else { return }
        do { try ClaudeSetup.setAntigravity(connect) } catch { NSAlert(error: error).runModal() }
        controller.model.isAntigravityConnected = ClaudeSetup.isAntigravityConnected
        if ClaudeSetup.isAntigravityConnected == true {
            antigravity.start()
            controller.model.answers[.antigravity] = nil
            askLimits(.antigravity, olderThan: 0)
            // Its limits are why this was turned on, so show them arrive.
            controller.open()
        } else {
            antigravityReports = []
            publish()
            forget(.antigravity)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.saveUsage()
        store.finish()
        approvals?.stop()
    }

    private func publishLimits() {
        controller.update(limits: limits.all)
        store.save(limits.all)
    }

    private func publish() {
        // Codex in a terminal is found both ways. Its terminal knows more, such as where to jump.
        let others = appSessions.filter { app in
            !terminalSessions.contains { $0.agent == app.agent && $0.folder == app.folder && app.folder != nil }
                // The Antigravity command, which only its terminal can place.
                && !(app.agent == .antigravity && app.pid == 0)
        }
        let inTerminals = AntigravitySource.fill(AppAgentSource.fill(terminalSessions, from: appSessions), from: antigravityReports)
        controller.update((claudeSessions + inTerminals + others).sorted(by: Session.inDisplayOrder))
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
