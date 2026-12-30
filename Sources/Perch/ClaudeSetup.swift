import AppKit

/// Connects every Claude account folder on this Mac at once.
enum ClaudeSetup {
    private static var connections: [ClaudeConnection] {
        ClaudeSource.findConfigDirs().map { ClaudeConnection(configDir: $0) }
    }

    /// Nil when Claude Code is not installed.
    static var isConnected: Bool? {
        let all = connections
        return all.isEmpty ? nil : all.allSatisfy(\.isConnected)
    }

    /// The accounts whose limits the person asked to see.
    static var connectedFolders: [URL] { connections.filter(\.isConnected).map(\.configDir) }

    private static var helper: URL {
        let folder = Bundle.main.executableURL!.deletingLastPathComponent()
        let named = folder.appendingPathComponent("perch-status")
        // What the compiler calls it, when Perch is run without being made into an app.
        return FileManager.default.fileExists(atPath: named.path) ? named : folder.appendingPathComponent("PerchStatus")
    }

    static func run(connect: Bool) throws -> String {
        for connection in connections {
            if connect { try connection.connect(helperSource: helper) } else if connection.isConnected { try connection.disconnect() }
        }
        return connect ? "Connected. Claude's limits appear in a few seconds." : "Disconnected. Your status line is back as it was."
    }

    /// Nil when Claude Code is not installed.
    static var asksPerch: Bool? {
        let all = connections
        return all.isEmpty ? nil : all.allSatisfy(\.asksPerch)
    }

    static func setApprovals(_ isOn: Bool) throws {
        for connection in connections {
            if isOn { try connection.connectApprovals(helperSource: helper) } else if connection.asksPerch { try connection.disconnectApprovals() }
        }
    }

    @MainActor static func confirmApprovals() -> Bool {
        let files = connections.map { "~/\($0.configDir.lastPathComponent)/settings.json" }.joined(separator: "\n")
        return ask("Answer Claude's permission requests from the notch?", """
        Perch will add one hook, PermissionRequest, to:
        \(files)

        When Claude asks to do something, the notch shows exactly what, with Allow and Deny. Its questions and plans can be answered there too. Nothing is ever allowed by itself. If Perch is closed, Claude asks in the terminal as it does now.

        Your other hooks stay as they are. A backup is saved first, and you can turn this off at any time.
        """, "Turn On")
    }

    // MARK: Antigravity

    private static var antigravity: ClaudeConnection {
        ClaudeConnection(configDir: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli"), agent: .antigravity)
    }
    static var antigravityFolder: URL { antigravity.folder }

    /// Nil without Antigravity's command, the only part of it that reports limits.
    static var isAntigravityConnected: Bool? {
        FileManager.default.fileExists(atPath: antigravity.configDir.path) ? antigravity.isConnected : nil
    }

    static func setAntigravity(_ isOn: Bool) throws {
        if isOn { try antigravity.connect(helperSource: helper) } else { try antigravity.disconnect() }
    }

    @MainActor static func confirmAntigravity() -> Bool {
        ask("Connect Perch to Antigravity?", """
        Perch will change one value, the status line command, in:
        ~/.gemini/antigravity-cli/settings.json

        Your status line keeps working. A backup is saved first, and you can disconnect at any time.

        Perch also asks the agy command for your limits, which uses nothing up. It answers with its own sign-in, which Perch never sees.
        """, "Connect")
    }

    @MainActor private static func ask(_ title: String, _ detail: String, _ button: String) -> Bool {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, detail)
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor static func confirm(connect: Bool) -> Bool {
        let alert = NSAlert()
        let files = connections.map { "~/\($0.configDir.lastPathComponent)/settings.json" }.joined(separator: "\n")
        if connect {
            alert.messageText = "Connect Perch to Claude Code?"
            alert.informativeText = """
            Perch will change one value, the status line command, in:
            \(files)

            Your own status line keeps running and looks the same. A backup is saved first, and you can disconnect at any time.

            Perch also asks Claude Code for your limits, which uses nothing up. It answers with its own sign-in, which Perch never sees.
            """
        } else {
            alert.messageText = "Disconnect Claude limits?"
            alert.informativeText = "This puts your own status line command back in:\n\(files)"
        }
        alert.addButton(withTitle: connect ? "Connect" : "Disconnect")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
