// Draws Resources/AppIcon.icns: a bird on its perch, which is the notch.
// Run with: scripts/make-icon.sh
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient { CGGradient(colorsSpace: space, colors: stops.map(\.0) as CFArray, locations: stops.map(\.1))! }
func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
func circle(_ center: CGPoint, _ r: Double) -> CGPath {
    CGPath(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2), transform: nil)
}
func rounded(inset: Double) -> CGPath {
    CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824).insetBy(dx: inset, dy: inset),
           cornerWidth: 186 - inset, cornerHeight: 186 - inset, transform: nil)
}
let everywhere: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    // Work on a 1024 grid with y pointing down. Shadows ignore this, so they use `unit`.
    let unit = Double(pixels) / 1024
    c.scaleBy(x: unit, y: -unit)
    c.translateBy(x: 0, y: -1024)
    func shadow(y: Double, blur: Double, _ color: CGColor) { c.setShadow(offset: CGSize(width: 0, height: -y * unit), blur: blur * unit, color: color) }

    drawTile(c, shadow)
    drawMark(c, shadow)

    // Lit edge.
    c.saveGState()
    c.addPath(rounded(inset: 0)); c.clip()
    c.addPath(rounded(inset: 2)); c.setLineWidth(5); c.replacePathWithStrokedPath(); c.clip()
    c.drawLinearGradient(gradient([(color(1, 1, 1, 0.55), 0), (color(1, 1, 1, 0.08), 0.45), (color(1, 1, 1, 0.3), 1)]),
                         start: p(160, 100), end: p(860, 924), options: [])
    c.restoreGState()
    return rep.representation(using: .png, properties: [:])!
}

func drawTile(_ c: CGContext, _ shadow: (Double, Double, CGColor) -> Void) {
    c.saveGState()
    shadow(12, 26, color(0.1, 0.03, 0, 0.35))
    c.addPath(rounded(inset: 0)); c.setFillColor(color(1, 0.5, 0.25)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(rounded(inset: 0)); c.clip()
    c.drawLinearGradient(gradient([(color(1, 0.8, 0.36), 0), (color(1, 0.54, 0.25), 0.55), (color(0.95, 0.31, 0.24), 1)]),
                         start: p(380, 100), end: p(620, 924), options: everywhere)
    c.restoreGState()
}

/// A circle pulled to a point at the top left: round in front, with the tail up.
func drop(_ center: CGPoint, _ r: Double) -> CGPath {
    let path = CGMutablePath()
    path.move(to: p(center.x - r, center.y - r))
    path.addLine(to: p(center.x, center.y - r))
    path.addArc(center: center, radius: r, startAngle: -.pi / 2, endAngle: .pi, clockwise: false)
    path.closeSubpath()
    return path
}

func drawMark(_ c: CGContext, _ shadow: (Double, Double, CGColor) -> Void) {
    let ink = color(0.09, 0.06, 0.07), middle = p(500, 474), r = 196.0

    // The notch.
    c.addPath(CGPath(roundedRect: CGRect(x: 252, y: 716, width: 520, height: 84), cornerWidth: 42, cornerHeight: 42, transform: nil))
    c.setFillColor(ink); c.fillPath()
    // Legs.
    c.setStrokeColor(ink); c.setLineWidth(24)
    for x in [462.0, 540] { c.move(to: p(x, 640)); c.addLine(to: p(x, 724)) }
    c.strokePath()
    // Beak.
    c.setLineJoin(.round); c.setLineWidth(18)
    c.move(to: p(676, 396)); c.addLine(to: p(764, 442)); c.addLine(to: p(676, 488)); c.closePath()
    c.setFillColor(ink); c.drawPath(using: .fillStroke)

    c.saveGState()
    shadow(14, 40, color(0.5, 0.1, 0, 0.35))
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    c.addPath(drop(middle, r)); c.clip()
    c.drawLinearGradient(gradient([(color(1, 1, 1), 0), (color(1, 0.95, 0.89), 1)]), start: p(440, 280), end: p(560, 670), options: everywhere)
    c.endTransparencyLayer()
    c.restoreGState()
    // Wing: the same shape, smaller.
    c.saveGState()
    c.addPath(drop(p(448, 522), 92)); c.clip()
    c.drawLinearGradient(gradient([(color(1, 0.72, 0.36), 0), (color(0.98, 0.45, 0.27), 1)]), start: p(370, 430), end: p(500, 620), options: everywhere)
    c.restoreGState()
    // Eye.
    c.addPath(circle(p(594, 408), 25)); c.setFillColor(ink); c.fillPath()
}

let folder = CommandLine.arguments[1]
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size)@2x.png"))
}
