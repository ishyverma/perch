import AppKit

let arguments = CommandLine.arguments

if arguments.contains("--dump") {
    let start = Date()
    let sessions = ClaudeSource(onChange: { _ in }).snapshot() + TerminalAgentSource(onChange: { _ in }).snapshot()
        + AppAgentSource(onChange: { _ in }).snapshot()
    for s in sessions {
        let app = TerminalJump.owningApp(of: s.pid)?.localizedName ?? "no app found"
        print("\(s.agent.name) | \(s.project) | \(s.state) | \(s.stepText) | \(s.activity.model ?? "-") | \(s.activity.contextTokens ?? 0) tokens | \(app)")
    }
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

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: NotchController!
    private var claude: ClaudeSource!
    private var terminals: TerminalAgentSource!
    private var apps: AppAgentSource!
    private var appSessions: [Session] = []
    private var claudeSessions: [Session] = []
    private var terminalSessions: [Session] = []
    private var claudeLimits: [Limit] = []
    private var codexLimits: [Limit] = []

    /// Opening Perch again shows the panel, since there is no window or Dock icon to click.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        controller.open()
        return false
    }

    private func quitOlderCopies() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where app != .current { app.terminate() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOlderCopies()
        controller = NotchController()
        startSources()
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
