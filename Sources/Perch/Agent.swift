import AppKit
import SwiftUI

enum Agent: String, CaseIterable, Codable {
    case claude, codex, gemini, antigravity, cursor, grok, hermes, opencode, amp, copilot

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .antigravity: "Antigravity"
        case .cursor: "Cursor"
        case .grok: "Grok Build"
        case .hermes: "Hermes"
        case .opencode: "OpenCode"
        case .amp: "Amp"
        case .copilot: "Copilot"
        }
    }

    /// Tints the row highlight.
    var tint: Color {
        switch self {
        case .claude: Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: Color(red: 0.48, green: 0.55, blue: 1)
        case .gemini, .antigravity: Color(red: 0.3, green: 0.55, blue: 1)
        case .amp: Color(red: 0.95, green: 0.3, blue: 0.2)
        case .cursor, .grok, .hermes, .opencode, .copilot: Color.ink
        }
    }

    /// Program names this agent runs as.
    private var commands: [String] {
        switch self {
        case .claude: ["claude"]
        case .codex: ["codex"]
        case .gemini: ["gemini"]
        case .antigravity: ["agy"]
        case .cursor: ["cursor-agent"]
        case .grok: ["grok"]
        case .hermes: ["hermes"]
        case .opencode: ["opencode", ".opencode"]
        case .amp: ["amp"]
        case .copilot: ["copilot"]
        }
    }

    init?(command: String) {
        guard let match = Agent.allCases.first(where: { $0.commands.contains(command) }) else { return nil }
        self = match
    }

    /// Drawn in plain white, so it has to turn black on a light panel.
    var hasWhiteLogo: Bool { [.cursor, .grok, .hermes, .opencode, .copilot].contains(self) }

    @MainActor private static var images: [Agent: NSImage] = [:]

    @MainActor var logo: NSImage {
        if let image = Agent.images[self] { return image }
        let image = LogoData.png[rawValue].flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:)) ?? NSImage()
        Agent.images[self] = image
        return image
    }
}
