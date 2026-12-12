import AppKit
import SwiftUI
import ThinkingOrbsKit

/// An orb that costs this app nothing while it spins.
///
/// One loop is drawn ahead of time and handed to Core Animation, which plays it
/// outside this process. Redrawing live woke the app 24 times a second.
struct OrbView: NSViewRepresentable {
    let state: OrbState
    let size: CGFloat
    let isRunning: Bool

    func makeNSView(context: Context) -> OrbLayerView { OrbLayerView() }
    func updateNSView(_ view: OrbLayerView, context: Context) { view.configure(state: state, isRunning: isRunning) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OrbLayerView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

final class OrbLayerView: NSView {
    private var state: OrbState?
    private var isRunning = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let layer = CALayer()
        layer.contentsGravity = .resizeAspect
        self.layer = layer
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(state: OrbState, isRunning: Bool) {
        guard state != self.state || isRunning != self.isRunning else { return }
        self.state = state
        self.isRunning = isRunning
        play()
    }

    /// Layers drop their animations when they leave a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        play()
    }

    private func play() {
        guard let state, let layer else { return }
        layer.removeAnimation(forKey: "spin")
        guard window != nil else { return }
        OrbLoop.frames(for: state) { [weak self] frames in
            guard let self, self.state == state, let layer = self.layer else { return }
            layer.contents = frames.first
            guard self.isRunning, self.window != nil, layer.animation(forKey: "spin") == nil else { return }
            let spin = CAKeyframeAnimation(keyPath: "contents")
            spin.values = frames
            spin.calculationMode = .discrete
            spin.duration = OrbLoop.duration
            spin.repeatCount = .infinity
            spin.speed = Float(Motion.speed)
            spin.isRemovedOnCompletion = false
            layer.add(spin, forKey: "spin")
        }
    }
}

@MainActor
private enum OrbLoop {
    nonisolated static let duration = 5.0
    nonisolated private static let fps = 24.0
    /// The end fades into the start over this long, which hides the seam.
    nonisolated private static let blend = 0.6
    /// The size the orb's geometry is designed at, and the pixels drawn for it.
    nonisolated private static let unit = 20.0
    nonisolated private static let pixels = 44

    private static var cache: [OrbState: [CGImage]] = [:]
    private static var waiting: [OrbState: [([CGImage]) -> Void]] = [:]

    static func frames(for state: OrbState, then use: @escaping ([CGImage]) -> Void) {
        if let frames = cache[state] { return use(frames) }
        waiting[state, default: []].append(use)
        guard waiting[state]?.count == 1 else { return }
        DispatchQueue.global(qos: .utility).async {
            let frames = render(state)
            DispatchQueue.main.async {
                cache[state] = frames
                waiting.removeValue(forKey: state)?.forEach { $0(frames) }
            }
        }
    }

    nonisolated private static func render(_ state: OrbState) -> [CGImage] {
        let preset = resolvePreset(state, .px20)
        return (0..<Int(duration * fps)).compactMap { index in
            let time = Double(index) / fps
            guard let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let scale = Double(pixels) / unit
            context.translateBy(x: 0, y: Double(pixels))
            context.scaleBy(x: scale, y: -scale)
            // Starts one loop in, so the last frames can fade into what comes before the first.
            let fade = max(0, (time - (duration - blend)) / blend)
            draw(orbFrame(preset, size: unit, t: (duration + time) * preset.speed), in: context, alpha: 1 - fade)
            if fade > 0 { draw(orbFrame(preset, size: unit, t: time * preset.speed), in: context, alpha: fade) }
            return context.makeImage()
        }
    }

    nonisolated private static func draw(_ frame: OrbFrame, in context: CGContext, alpha: Double) {
        for line in frame.lines {
            context.setStrokeColor(gray: 1 - min(1, max(0, line.white)), alpha: line.a * alpha)
            context.setLineWidth(line.w)
            context.move(to: CGPoint(x: line.x1, y: line.y1))
            context.addLine(to: CGPoint(x: line.x2, y: line.y2))
            context.strokePath()
        }
        for dot in frame.dots {
            context.setFillColor(gray: 1 - min(1, max(0, dot.white)), alpha: dot.a * alpha)
            context.fillEllipse(in: CGRect(x: dot.x - dot.r, y: dot.y - dot.r, width: dot.r * 2, height: dot.r * 2))
        }
    }
}
