import AppKit
import SwiftUI

/// Dark, light, or whatever the Mac is set to. The closed notch is always black, like the
/// real one it extends.
enum Look: String, CaseIterable {
    case dark = "Dark", light = "Light", auto = "Same as Mac"

    /// Nil follows the Mac.
    var appearance: NSAppearance? {
        switch self {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .auto: nil
        }
    }
}

extension Color {
    /// Text and lines: white on the dark panel, black on the light one.
    static let ink = either(dark: .white, light: .black)
    /// What ink is written on.
    static let paper = either(dark: .black, light: .white)
    /// The system's own orange, green and red are too pale to read on white.
    static let warn = either(dark: .systemOrange, light: NSColor(srgbRed: 0.72, green: 0.33, blue: 0, alpha: 1))
    static let good = either(dark: .systemGreen, light: NSColor(srgbRed: 0.05, green: 0.46, blue: 0.2, alpha: 1))
    static let bad = either(dark: .systemRed, light: NSColor(srgbRed: 0.75, green: 0.1, blue: 0.1, alpha: 1))

    private static func either(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? light : dark })
    }
}
