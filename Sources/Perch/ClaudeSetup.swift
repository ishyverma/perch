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

    static func run(connect: Bool) throws -> String {
        let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("perch-status")
        for connection in connections {
            if connect { try connection.connect(helperSource: helper) } else if connection.isConnected { try connection.disconnect() }
        }
        return connect ? "Connected. Claude's limits appear after its next reply." : "Disconnected. Your status line is back as it was."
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

            Perch does not use your Claude login.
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
