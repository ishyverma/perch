import AppKit
import SwiftUI

/// The panel's surface. Solid black where it meets the notch, so the two read as
/// one piece, then clearing to blurred glass toward the bottom.
struct Glass<Outline: View>: View {
    let isOpen: Bool
    /// Where the fade starts, from the top.
    let solidHeight: CGFloat
    let height: CGFloat
    /// How tall the notch itself is. It stays black, whatever the theme.
    let neck: CGFloat
    @ViewBuilder let outline: Outline
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    /// The fade keeps its open size while closing. Shrinking it at once left bare,
    /// grey glass for a few frames.
    @State private var openHeight: CGFloat = 400

    var body: some View {
        ZStack(alignment: .top) {
            if !reduceTransparency {
                Blur()
                // White needs more of itself than black to keep text readable over any window.
                let (middle, end) = colorScheme == .dark ? (0.70, 0.34) : (0.88, 0.72)
                LinearGradient(stops: [.init(color: .paper, location: 0), .init(color: .paper, location: solidHeight / max(openHeight, 1)),
                                       .init(color: .paper.opacity(middle), location: min(1, (solidHeight + 110) / max(openHeight, 1))),
                                       .init(color: .paper.opacity(end), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: openHeight + 24)
            } else {
                Color.paper
            }
            Color.black.frame(height: neck)
            // Covers the glass while closed, so the closed notch is plain black.
            Color.black.opacity(isOpen ? 0 : 1)
                .animation(.easeOut(duration: isOpen ? 0.22 : 0.08).speed(Motion.speed), value: isOpen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .mask { outline }
        .onChange(of: height, initial: true) { _, height in if isOpen { openHeight = height } }
    }
}

private struct Blur: NSViewRepresentable {
    /// Recordings draw the desktop in the same window, so the blur must look there instead.
    @Environment(\.blursWithinWindow) private var blursWithinWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = blursWithinWindow ? .withinWindow : .behindWindow
        // This panel is never the key window, which would otherwise turn the blur off.
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct BlursWithinWindowKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var blursWithinWindow: Bool {
        get { self[BlursWithinWindowKey.self] }
        set { self[BlursWithinWindowKey.self] = newValue }
    }
}
