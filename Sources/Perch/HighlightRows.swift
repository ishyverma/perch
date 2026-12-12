import SwiftUI

/// Where the mouse is, from the top left of the panel. Nil when it is elsewhere.
/// Kept apart from the model, so moving the mouse redraws only what it touches.
@MainActor
final class Pointer: ObservableObject {
    static let shared = Pointer()
    @Published var location: CGPoint?
    /// Rows lit so far, for the hover test.
    var litRows: [Int] = []
}

/// Rows with one highlight that slides between them.
///
/// The highlight is a clip path. Its leading edge arrives first and the other
/// follows, and a brighter copy of the text sits inside it, so letters change
/// exactly where the edge crosses them.
struct HighlightRows<Rows: View, Bright: View>: View {
    let count: Int
    let rowHeight: CGFloat
    let isOpen: Bool
    /// The part of the panel where rows can be seen, for lists that scroll.
    var viewport: CGRect?
    /// Highlights a row without the mouse.
    var selectedRow: Int?
    let tint: (Int) -> Color
    @ViewBuilder let rows: Rows
    @ViewBuilder let bright: (Int) -> Bright

    @Environment(\.pageOrigin) private var pageOrigin
    @State private var row = 0
    @State private var previous = 0
    @State private var isHovering = false
    /// False for the first row touched, which lights up in place instead of sliding in.
    @State private var slides = false
    @State private var frame = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            clipped { tint(row).opacity(0.28) }
            rows
            clipped {
                // Only the rows the highlight can be touching.
                ZStack(alignment: .top) {
                    ForEach(Array(min(row, previous)...max(row, previous)).filter { $0 < count }, id: \.self) { index in
                        bright(index).frame(height: rowHeight).offset(y: CGFloat(index) * rowHeight)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .accessibilityHidden(true)
        }
        .frame(height: CGFloat(count) * rowHeight, alignment: .top)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("page")) } action: { frame = $0; follow(Pointer.shared.location) }
        .onReceive(Pointer.shared.$location) { follow($0) }
        .onChange(of: isOpen) { _, open in if !open { isHovering = false } }
        .onChange(of: selectedRow) { _, row in
            if let row { highlight(row) } else { isHovering = false }
        }
    }

    private func clipped<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let content = content()
        return Animated(value: CGFloat(row) * rowHeight) { top in
            Animated(value: CGFloat(row + 1) * rowHeight) { bottom in
                content.clipShape(HighlightShape(top: top, bottom: bottom))
            }
            .animation(edge(leads: row >= previous), value: row)
        }
        .animation(edge(leads: row < previous), value: row)
        .opacity(isHovering ? 1 : 0)
        .animation(.easeOut(duration: 0.15).speed(Motion.speed), value: isHovering)
        .allowsHitTesting(false)
    }

    private func edge(leads: Bool) -> Animation? {
        guard slides, !reduceMotion else { return nil }
        return leads ? Motion.highlightLead : Motion.highlightTrail
    }

    private func follow(_ location: CGPoint?) {
        // A row chosen without the mouse stays until it is cleared.
        guard selectedRow == nil else { return }
        let location = location.map { CGPoint(x: $0.x - pageOrigin.x, y: $0.y - pageOrigin.y) }
        guard isOpen, count > 0, let location, frame.contains(location), viewport?.contains(location) ?? true else {
            if isHovering { isHovering = false }
            return
        }
        highlight(Int((location.y - frame.minY) / rowHeight))
    }

    private func highlight(_ next: Int) {
        let next = min(max(next, 0), max(count - 1, 0))
        guard next != row || !isHovering else { return }
        slides = isHovering
        previous = isHovering ? row : next
        row = next
        isHovering = true
        Pointer.shared.litRows.append(next)
    }
}
