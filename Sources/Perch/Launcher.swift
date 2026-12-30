import AppKit

/// The account to start the next session on.
struct BestAccount: Equatable {
    let agent: Agent
    let account: String?
    /// The least left on any of its limits, which is the one that stops it first.
    let left: Int

    var name: String { [agent.name, account].compactMap { $0 }.joined(separator: " ") }

    /// Old figures say nothing about now.
    private static let trusted: TimeInterval = 6 * 3600

    static func find(in limits: [Limit], now: Date = Date()) -> BestAccount? {
        let accounts = Dictionary(grouping: limits.filter { [.claude, .codex].contains($0.agent) }) { [$0.agent.rawValue, $0.account ?? ""] }
        let all = accounts.values.compactMap { limits -> BestAccount? in
            guard limits.allSatisfy({ $0.resetsAt <= now || now.timeIntervalSince($0.observedAt) < trusted }),
                  let left = limits.map({ RaceLane($0, now: now).left }).min(), left > 0 else { return nil }
            return BestAccount(agent: limits[0].agent, account: limits[0].account, left: left)
        }
        return all.max { ($0.left, $1.name) < ($1.left, $0.name) }
    }
}

enum Launcher {
    /// Opens a new terminal window in `folder` and starts, or goes on with, a session there.
    static func start(_ agent: Agent, account: String? = nil, in folder: String, resuming id: String? = nil, saying prompt: String? = nil) throws {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        let place = home.appendingPathComponent("Library/Application Support/Perch/launch")
        try files.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = place.appendingPathComponent("\(agent.name) \(UUID().uuidString.prefix(4)).command")
        try Data(script(agent, account: account, in: folder, resuming: id, saying: prompt, home: home.path).utf8).write(to: file)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        // Opens in whichever app the person has chosen for these files: Terminal unless changed.
        NSWorkspace.shared.open(file)
    }

    static func script(_ agent: Agent, account: String?, in folder: String, resuming id: String?, saying prompt: String? = nil, home: String) -> String {
        var command = agent == .codex ? "codex" : "claude"
        if agent == .claude, let account { command = "CLAUDE_CONFIG_DIR=\(quoted("\(home)/.claude-\(account)")) claude" }
        if let id { command += agent == .codex ? " resume \(quoted(id))" : " --resume \(quoted(id))" }
        if let prompt { command += " -- \(quoted(prompt))" }
        // An interactive login shell, so the agent is found wherever the person's own shell finds it.
        return """
        #!/bin/zsh
        rm -f -- "$0"
        cd -- \(quoted(folder)) || exit 1
        exec "${SHELL:-/bin/zsh}" -l -i -c \(quoted(command))

        """
    }

    private static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
