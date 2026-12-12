import SwiftUI

/// Every spring in the app. Width and height move on separate springs, so the
/// shape stretches like a physical thing instead of scaling like a picture.
/// Springs keep their speed when interrupted, so reversing mid-way never jumps.
enum Motion {
    /// Below 1 only while filming: the app runs in slow motion and the film is sped back
    /// up, so every frame of a 120 fps video is a real one.
    nonisolated(unsafe) static var speed = 1.0
    static func width(opening: Bool) -> Animation {
        opening ? .spring(response: 0.23, dampingFraction: 0.80).speed(speed) : .spring(response: 0.22, dampingFraction: 0.95).speed(speed)
    }
    static func height(opening: Bool) -> Animation {
        opening ? .spring(response: 0.26, dampingFraction: 0.86).speed(speed) : .spring(response: 0.19, dampingFraction: 1).speed(speed)
    }
    /// Logos lower in the list are slightly heavier, so they arrive as a wave with no delays.
    static func logo(index: Int, opening: Bool) -> Animation {
        opening ? .spring(response: 0.23 + Double(index) * 0.012, dampingFraction: 0.82).speed(speed)
                : .spring(response: 0.20, dampingFraction: 0.95).speed(speed)
    }
    static func content(showing: Bool) -> Animation {
        showing ? .easeOut(duration: 0.13).speed(speed) : .easeOut(duration: 0.07).speed(speed)
    }
    static let race = Animation.spring(response: 0.50, dampingFraction: 0.86).speed(speed)
    static let droplet = Animation.spring(response: 0.40, dampingFraction: 0.72).speed(speed)
    static let dropletReturn = Animation.spring(response: 0.36, dampingFraction: 1).speed(speed)
    /// The edge facing the next row leads; the other follows.
    static let highlightLead = Animation.spring(response: 0.22, dampingFraction: 0.86).speed(speed)
    static let highlightTrail = Animation.spring(response: 0.36, dampingFraction: 0.84).speed(speed)
    static let swap = Animation.spring(response: 0.30, dampingFraction: 1).speed(speed)
    /// Tabs pushing each other sideways.
    static let pushDuration = 0.36
    static let push = Animation.spring(response: pushDuration, dampingFraction: 1).speed(speed)
    static let reduced = Animation.easeOut(duration: 0.15).speed(speed)
}

/// Rebuilds its content with the in-between value on every frame.
struct Animated<Content: View>: View, Animatable {
    var value: CGFloat
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { value }
        set { value = newValue }
    }
    var body: some View { content(value) }
}

/// The outline: a neck exactly as wide as the notch inside the menu bar, then a
/// body that widens below it. Menus on either side stay visible and clickable.
struct NotchShape: Shape {
    var width: CGFloat
    var height: CGFloat
    let neck: CGSize

    func path(in rect: CGRect) -> Path {
        let extra = max(0, (width - neck.width) / 2)
        let drop = max(0, height - neck.height)
        let flare: CGFloat = 5
        let joint = min(8, extra / 2)
        let shoulder = min(20, extra / 2, drop / 2)
        let radius = min(11 + extra * 0.12, 22, height / 2)
        let bottom = height
        // Pulls curves tighter than a circle, close to Apple's continuous corners.
        let k: CGFloat = 0.36

        // Right half from the top center, then mirrored.
        func side(_ sign: CGFloat) -> [(CGPoint, CGPoint?, CGPoint?)] {
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.midX + sign * x, y: rect.minY + y) }
            let n = neck.width / 2, w = n + extra, m = neck.height
            return [
                (p(n + flare, 0), nil, nil),
                (p(n, flare), p(n + flare * k, 0), p(n, flare * k)),
                (p(n, m - joint), nil, nil),
                (p(n + joint, m), p(n, m - joint * k), p(n + joint * k, m)),
                (p(w - shoulder, m), nil, nil),
                (p(w, m + shoulder), p(w - shoulder * k, m), p(w, m + shoulder * k)),
                (p(w, bottom - radius), nil, nil),
                (p(w - radius, bottom), p(w, bottom - radius * k), p(w - radius * k, bottom)),
            ]
        }
        var path = Path()
        let right = side(1), left = side(-1)
        path.move(to: right[0].0)
        for (point, c1, c2) in right.dropFirst() {
            if let c1, let c2 { path.addCurve(to: point, control1: c1, control2: c2) } else { path.addLine(to: point) }
        }
        path.addLine(to: left.last!.0)
        // Walking back up, each curve's control points swap.
        for index in stride(from: left.count - 1, to: 0, by: -1) {
            let target = left[index - 1].0
            if let c1 = left[index].1, let c2 = left[index].2 {
                path.addCurve(to: target, control1: c2, control2: c1)
            } else {
                path.addLine(to: target)
            }
        }
        path.closeSubpath()
        return path
    }
}

/// Clip path for the row highlight, cut by its top and bottom edges. The edges
/// move on separate springs, so it stretches toward the next row and catches up.
struct HighlightShape: Shape {
    let top: CGFloat
    let bottom: CGFloat

    func path(in rect: CGRect) -> Path {
        let box = CGRect(x: rect.minX + 8, y: rect.minY + top, width: rect.width - 16, height: max(0, bottom - top))
        return Path(roundedRect: box, cornerRadius: 12, style: .continuous)
    }
}

/// A drop that pulls away from the notch. Give it an already animated `progress`. Blurring and then thresholding the
/// two shapes joins them with a liquid neck; text is drawn separately, so it stays sharp.
struct Droplet: View {
    let progress: CGFloat
    let notch: CGSize
    let size: CGSize
    static let gap: CGFloat = 12

    static func centerY(_ progress: CGFloat, notch: CGSize, size: CGSize) -> CGFloat {
        let start = notch.height - size.height / 2 - 4
        return start + (notch.height + gap + size.height / 2 - start) * progress
    }

    var body: some View {
        Canvas { context, canvas in
            guard progress > 0.001 else { return }
            // Holds the drawn area at full size. Without it the backing layer is resized
            // as the drop grows, and can show one frame in the wrong place.
            context.fill(Path(CGRect(origin: .zero, size: canvas)), with: .color(.black.opacity(0.004)))
            let center = CGPoint(x: canvas.width / 2, y: Self.centerY(progress, notch: notch, size: size))
            // Leaves as a small bead, then spreads to full width.
            let spread = min(1, max(0, (progress - 0.15) / 0.85)) + max(0, progress - 1)
            let width = size.height + (size.width - size.height) * spread
            context.addFilter(.alphaThreshold(min: 0.5, color: .black))
            context.addFilter(.blur(radius: 7))
            context.drawLayer { layer in
                // Slightly inside the real outline, so only the neck shows.
                let body = CGRect(x: canvas.width / 2 - notch.width / 2 + 6, y: -30, width: notch.width - 12, height: notch.height + 28)
                layer.fill(Path(roundedRect: body, cornerRadius: 12), with: .color(.black))
                let drop = CGRect(x: center.x - width / 2, y: center.y - size.height / 2, width: width, height: size.height)
                layer.fill(Path(roundedRect: drop, cornerRadius: size.height / 2), with: .color(.black))
            }
        }
    }
}
