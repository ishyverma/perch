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
    private var claudeLimits: [Limit] = []
    private var codexLimits: [Limit] = []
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
        controller = NotchController(account: account, defaults: isTest ? UserDefaults(suiteName: "perch.test")! : .standard)
        account.start()
        if arguments.contains("--demo-still") {
            controller.followsPointer = false
            controller.update(Demo.sessions(beat: 0))
        } else if arguments.contains("--cpu-test") {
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
            MainActor.assumeIsolated { self?.claudeLimits = limits; self?.publishLimits() }
        })
        terminals = TerminalAgentSource(onChange: { [weak self] sessions in
            MainActor.assumeIsolated { self?.terminalSessions = sessions; self?.publish() }
        }, onLimits: { [weak self] limits in
            MainActor.assumeIsolated { self?.codexLimits = limits; self?.publishLimits() }
        })
        controller.model.isClaudeConnected = ClaudeSetup.isConnected
        controller.onToggleClaude = { [weak self] in self?.toggleClaude() }
        apps = AppAgentSource { [weak self] sessions in
            MainActor.assumeIsolated { self?.appSessions = sessions; self?.publish() }
        }
        claude.start()
        terminals.start()
        apps.start()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.claude.refresh() } }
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
    }

    private func publishLimits() { controller.update(limits: claudeLimits + codexLimits) }

    private func publish() {
        // Codex in a terminal is found both ways. Its terminal knows more, such as where to jump.
        let others = appSessions.filter { app in
            !terminalSessions.contains { $0.agent == app.agent && $0.folder == app.folder && app.folder != nil }
                // The Antigravity command, which only its terminal can place.
                && !(app.agent == .antigravity && app.pid == 0)
        }
        controller.update((claudeSessions + AppAgentSource.fill(terminalSessions, from: appSessions) + others).sorted(by: Session.inDisplayOrder))
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
