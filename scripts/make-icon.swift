// Draws Resources/AppIcon.icns: three agents meeting at one point.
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
    shadow(12, 26, color(0, 0, 0.1, 0.35))
    c.addPath(rounded(inset: 0)); c.setFillColor(color(0.17, 0.17, 0.9)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(rounded(inset: 0)); c.clip()
    c.drawLinearGradient(gradient([(color(0.2, 0.46, 0.99), 0), (color(0.16, 0.19, 0.91), 0.55), (color(0.36, 0.2, 0.93), 1)]),
                         start: p(160, 120), end: p(800, 924), options: everywhere)
    // Eased falloff, so the light has no visible edge.
    func glow(_ center: CGPoint, _ radius: Double, _ r: Double, _ g: Double, _ b: Double, _ strength: Double) {
        let stops = stride(from: 0.0, through: 1, by: 0.125).map { t in (color(r, g, b, strength * pow(cos(t * .pi / 2), 2)), CGFloat(t)) }
        c.drawRadialGradient(gradient(stops), startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
    glow(p(110, 130), 760, 0.38, 0.8, 1, 0.95)
    glow(p(930, 930), 620, 0.64, 0.28, 1, 0.95)
    c.restoreGState()
}

func drawMark(_ c: CGContext, _ shadow: (Double, Double, CGColor) -> Void) {
    let middle = p(512, 546), reach = 134.0, radius = 160.0
    let angles = [-90.0, 30, 150].map { $0 * .pi / 180 }
    let petals = angles.map { circle(p(middle.x + reach * cos($0), middle.y + reach * sin($0)), radius) }

    c.saveGState()
    shadow(16, 46, color(0.04, 0.03, 0.45, 0.45))
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    let all = CGMutablePath()
    petals.forEach { all.addPath($0) }
    c.addPath(all); c.clip(using: .winding)
    c.drawLinearGradient(gradient([(color(1, 1, 1), 0), (color(0.96, 0.97, 1), 0.5), (color(0.76, 0.79, 1), 1)]),
                         start: p(330, 270), end: p(760, 800), options: everywhere)
    // Every petal lies under the next one round the circle, so none is on top.
    // Each receives only that neighbor's shadow. The hole covers the one spot where all three meet.
    for (index, petal) in petals.enumerated() {
        let above = petals[(index + 1) % petals.count]
        c.saveGState()
        c.addPath(petal.subtracting(above)); c.clip()
        shadow(0, 70, color(0.16, 0.2, 0.78, 0.6))
        c.addPath(above); c.setFillColor(color(0.93, 0.94, 1)); c.fillPath()
        c.restoreGState()
    }

    c.setBlendMode(.clear)
    c.addPath(circle(middle, 62)); c.fillPath()
    c.endTransparencyLayer()
    c.restoreGState()
}

let folder = CommandLine.arguments[1]
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size)@2x.png"))
}
