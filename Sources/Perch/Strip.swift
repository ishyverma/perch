import AppKit
import SwiftUI

/// Pages side by side on one strip, which slides without this app drawing a frame of it.
///
/// Only the strip moves, so two pages can never overlap, however fast the person
/// changes their mind. Each page is drawn once, and Core Animation moves the result in
/// the window server, at the display's full rate even when the main thread is busy.
struct Strip: NSViewRepresentable {
    /// The page in view.
    let index: Int
    /// From one page to the next. Two strips with the same step stay side by side.
    let step: CGFloat
    let isAnimated: Bool
    let size: CGSize
    /// Where a page sits in the panel, so rows can find the pointer.
    var origin = CGPoint.zero
    let isOpen: () -> Bool
    /// Read once. Each must watch the model by itself.
    let pages: [AnyView]

    func makeNSView(context: Context) -> StripView {
        let hosts = pages.map { page in
            let host = ClickHostingView(rootView: page
                .frame(width: size.width, height: size.height, alignment: .top)
                .coordinateSpace(name: "page")
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
                .environment(\.pageOrigin, origin))
            host.sizingOptions = []
            host.hearsPointer = isOpen
            return host
        }
        return StripView(pages: hosts, step: step, size: size, index: index)
    }
    func updateNSView(_ view: StripView, context: Context) { view.show(index, isAnimated: isAnimated) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StripView, context: Context) -> CGSize? { size }
}

final class StripView: NSView {
    let pages: [NSView]
    private let strip = NSView()
    private let step: CGFloat
    private var index: Int
    /// False until one update after the panel opens, so nothing slides as it appears.
    private var mayMove = false

    init(pages: [NSView], step: CGFloat, size: CGSize, index: Int) {
        (self.pages, self.step, self.index) = (pages, step, index)
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        strip.wantsLayer = true
        strip.frame = CGRect(x: -CGFloat(index) * step, y: 0, width: step * CGFloat(pages.count - 1) + size.width, height: size.height)
        for (index, page) in pages.enumerated() {
            page.wantsLayer = true
            page.frame = CGRect(origin: CGPoint(x: CGFloat(index) * step, y: 0), size: size)
            strip.addSubview(page)
        }
        addSubview(strip)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Only pages take clicks, never the space around them.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let found = super.hitTest(point)
        return found === self || found === strip ? nil : found
    }

    func show(_ next: Int, isAnimated: Bool) {
        defer { mayMove = isAnimated }
        guard next != index, let layer = strip.layer else { return }
        let distance = CGFloat(next - index) * step
        index = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.setFrameOrigin(CGPoint(x: -CGFloat(next) * step, y: 0))
        CATransaction.commit()
        guard isAnimated, mayMove else { return layer.removeAllAnimations() }
        // Added on top of any slide still running, so changing one's mind halfway
        // keeps both place and speed.
        let slide = CASpringAnimation(perceptualDuration: Motion.pushDuration, bounce: 0)
        slide.keyPath = "position.x"
        slide.isAdditive = true
        slide.fromValue = distance
        slide.toValue = 0
        slide.duration = slide.settlingDuration
        slide.speed = Float(Motion.speed)
        slide.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        layer.add(slide, forKey: nil)
    }
}

private struct PageOriginKey: EnvironmentKey { static let defaultValue = CGPoint.zero }
extension EnvironmentValues {
    /// Top left of the enclosing page, measured in the panel.
    var pageOrigin: CGPoint {
        get { self[PageOriginKey.self] }
        set { self[PageOriginKey.self] = newValue }
    }
}
