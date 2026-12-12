import AppKit
import os

/// Opens and closes the panel repeatedly and reports main-thread frame timing.
/// It cannot see drops in the window server; use Instruments for that.
@MainActor
final class Bench: NSObject {
    private let controller: NotchController
    private var times: [CFTimeInterval] = []
    private var link: CADisplayLink?
    private var responses: [Double] = []

    init(_ controller: NotchController) { self.controller = controller }

    func run() {
        controller.followsPointer = false
        guard let screen = NSScreen.main else { return }
        let link = screen.displayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        step(0)
    }

    @objc private func tick(_ link: CADisplayLink) { times.append(CACurrentMediaTime()) }

    private func step(_ count: Int) {
        guard count < 40 else { return finish() }
        let start = CACurrentMediaTime()
        if count % 2 == 0 { controller.open() } else { controller.close() }
        // Forces SwiftUI layout and drawing now, so the cost is included.
        CATransaction.flush()
        responses.append((CACurrentMediaTime() - start) * 1000)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { self.step(count + 1) }
    }

    private func finish() {
        link?.invalidate()
        let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
        let cost = responses.sorted()
        func p(_ values: [Double], _ q: Double) -> String { String(format: "%.1f", values[Int(Double(values.count - 1) * q)]) }
        let late = gaps.filter { $0 > 12.5 }.count
        print("open/close main-thread cost: p50 \(p(cost, 0.5)) ms, p95 \(p(cost, 0.95)) ms, max \(p(cost, 1)) ms")
        print("frame gap: p50 \(p(gaps, 0.5)) ms, p99 \(p(gaps, 0.99)) ms, max \(p(gaps, 1)) ms")
        print("late frames (over 12.5 ms): \(late) of \(gaps.count)")
        controller.close()
        measure("closed", after: 2) {
            self.controller.open()
            self.measure("open", after: 2) { NSApp.terminate(nil) }
        }
    }

    private func measure(_ name: String, after delay: Double, then next: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let start = Self.cpuSeconds()
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                print(String(format: "CPU while %@: %.1f%%", name, (Self.cpuSeconds() - start) / 8 * 100))
                next()
            }
        }
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}

/// Changes tabs over and over while agents finish halfway through each slide, and
/// reports how long the main thread was busy at a stretch. Anything longer than
/// one frame, 8.3 ms at 120 Hz, is a hitch the person can see.
@MainActor
final class TabBench: NSObject {
    private let controller: NotchController
    private var ticks: [CFTimeInterval] = []
    private var busy: [Double] = []
    private var woke = CACurrentMediaTime()
    private var link: CADisplayLink?

    init(_ controller: NotchController) { self.controller = controller }

    @objc private func tick(_ link: CADisplayLink) { ticks.append(CACurrentMediaTime()) }

    func run() {
        controller.followsPointer = false
        controller.loadsSkills = !arguments.contains("--no-skills")
        let model = controller.model
        (model.macs, model.team, model.isSharing, model.account) = (Demo.macs(), "Acme", true, .signedIn(email: "you@acme.co"))
        controller.update(limits: Demo.limits())
        controller.update(Demo.sessions(beat: 0))
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, .max) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                if activity == .afterWaiting { self.woke = CACurrentMediaTime() } else { self.busy.append((CACurrentMediaTime() - self.woke) * 1000) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        let link = NSScreen.main!.displayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        Task {
            func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
            controller.open()
            await wait(2500)
            let order: [NotchModel.Tab] = [.skills, .macs, .now, .macs, .skills, .now]
            for (name, finishes) in [("first round", false), ("tabs only", false), ("tabs, an agent finishing in each", true)] {
                busy = []; ticks = []
                for round in 0..<3 {
                    for (index, tab) in order.enumerated() {
                        model.tab = tab
                        await wait(100)
                        if finishes {
                            var list = Demo.sessions(beat: 0)
                            // One agent stops in one change and starts in the next.
                            if (round * order.count + index) % 2 == 0 { list[0].state = .idle }
                            controller.update(list.sorted(by: Session.inDisplayOrder))
                        }
                        await wait(500)
                    }
                }
                let work = busy.sorted(), gaps = zip(ticks.dropFirst(), ticks).map { ($0 - $1) * 1000 }.sorted()
                func p(_ values: [Double], _ q: Double) -> String { String(format: "%.1f", values[Int(Double(values.count - 1) * q)]) }
                print("\(name): busy p95 \(p(work, 0.95)), p99 \(p(work, 0.99)), max \(p(work, 1)) ms, \(work.filter { $0 > 8.3 }.count) over a frame; "
                      + "late frames \(gaps.filter { $0 > 12.5 }.count) of \(gaps.count), worst \(p(gaps, 1)) ms")
            }
            // The proof: block the main thread for a quarter of a second in the middle of
            // a slide, and look from another thread whether the picture still moves.
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Capture.self)
            let number = UInt32(NSApp.windows.max { $0.frame.height < $1.frame.height }!.windowNumber)
            let seen = OSAllocatedUnfairLock(initialState: Set<Data>())
            model.tab = .macs
            await wait(40)
            DispatchQueue.global(qos: .userInteractive).async {
                for _ in 0..<8 {
                    if let image = capture(.null, 8, number, 1)?.takeRetainedValue(), let data = image.dataProvider?.data as Data? { seen.withLock { _ = $0.insert(data) } }
                    usleep(22_000)
                }
            }
            usleep(250_000)
            print("main thread blocked for 250 ms: \(seen.withLock { $0.count }) different pictures of the slide meanwhile")
            NSApp.terminate(nil)
        }
    }
}

/// Changes tabs at random speeds, as an impatient person would, and checks that two
/// pages never share the same space, and that the right one ends up in view.
@MainActor
enum TabStress {
    static func run(_ controller: NotchController) {
        controller.followsPointer = false
        let model = controller.model
        (model.macs, model.team, model.isSharing, model.account) = (Demo.macs(), "Acme", true, .signedIn(email: "you@acme.co"))
        controller.update(Demo.sessions(beat: 0))
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func strips(_ all: [NSView]) -> [StripView] { all.compactMap { $0 as? StripView } }
        func pageViews(_ all: [NSView]) -> [NSView] { strips(all).first { $0.pages.count > 1 }?.pages ?? [] }
        func left(_ view: NSView, in root: CALayer) -> CGFloat? {
            guard let layer = view.layer?.presentation(), layer.opacity > 0.05 else { return nil }
            return layer.convert(layer.bounds, to: root).minX
        }
        Task {
            func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
            controller.open()
            await wait(1500)
            let content = NSApp.windows.max { $0.frame.height < $1.frame.height }!.contentView!
            let width = NotchModel.openWidth, home = (NotchModel.canvas.width - width) / 2
            var random = SystemRandomNumberGenerator(), overlaps = 0, wrongEnds = 0, looks = 0, apart = 0
            for round in 1...60 {
                for _ in 0..<Int.random(in: 1...6, using: &random) {
                    model.tab = NotchModel.Tab.allCases.randomElement(using: &random)!
                    if Bool.random(using: &random) {
                        var list = Demo.sessions(beat: 0)
                        if Bool.random(using: &random) { list[0].state = .idle }
                        controller.update(list.sorted(by: Session.inDisplayOrder))
                    }
                    for _ in 0..<Int.random(in: 2...30, using: &random) {
                        await wait(12)
                        guard let root = content.layer?.presentation() else { continue }
                        let all = views(content), pages = pageViews(all).compactMap { left($0, in: root) }
                            .filter { abs($0 - home) < width - 2 }.sorted()
                        looks += 1
                        if zip(pages, pages.dropFirst()).contains(where: { $1 - $0 < width - 4 }) { overlaps += 1 }
                        // The logos are a separate layer over the first page, and must move with it.
                        if let logos = strips(all).first { $0.pages.count == 1 }?.pages.first.flatMap({ left($0, in: root) }),
                           let now = pageViews(all).first.flatMap({ left($0, in: root) }),
                           abs(now - home) < width - 2, abs(logos - (now - home)) > 4 { apart += 1 }
                    }
                }
                await wait(900)
                guard let root = content.layer?.presentation() else { continue }
                let pages = pageViews(views(content))
                let shown = pages.indices.filter { left(pages[$0], in: root).map { abs($0 - home) < width - 2 } ?? false }
                if shown != [NotchModel.Tab.allCases.firstIndex(of: model.tab)!] { wrongEnds += 1; if wrongEnds < 4 { print("round \(round): on \(model.tab), showing pages \(shown)") } }
            }
            print("overlapping in \(overlaps) of \(looks) looks, logos apart in \(apart), wrong at rest \(wrongEnds) of 60")
            NSApp.terminate(nil)
        }
    }
}

/// CPU while closed and open, first with nothing happening, then with one agent
/// update a second. Uses fixed sessions and ignores the pointer, so runs compare.
@MainActor
enum CPUTest {
    static func run(_ controller: NotchController) {
        controller.followsPointer = false
        controller.model.skills = Demo.skills
        controller.loadsSkills = false
        controller.update(limits: Demo.limits())
        Task {
            @MainActor func still(_ tokens: Int = 0) -> [Session] {
                var list = Demo.sessions(beat: 0)
                for index in list.indices where list[index].state == .working { list[index].activity.contextTokens = 50_000 + tokens * 1_000 }
                return list
            }
            @MainActor func measure(_ name: String, updating: Bool) async {
                try? await Task.sleep(for: .seconds(2.5))
                let start = Bench.cpuSeconds()
                for second in 1...6 {
                    if updating { controller.update(still(second)) }
                    try? await Task.sleep(for: .seconds(1))
                }
                print(String(format: "%@: %.1f%%", name, (Bench.cpuSeconds() - start) / 6 * 100))
            }
            controller.update(still())
            await measure("closed, still", updating: false)
            await measure("closed, 1 update a second", updating: true)
            controller.open()
            await measure("open, still", updating: false)
            await measure("open, 1 update a second", updating: true)
            controller.close()
            await measure("closed again, still", updating: false)
            // The pointer circles over the hidden panel, which must cost nothing. Moves the real pointer.
            let home = CGEvent(source: nil)?.location ?? .zero, start = Bench.cpuSeconds()
            let middle = (NSScreen.main?.frame.width ?? 1440) / 2
            for step in 0..<360 {
                let angle = Double(step) / 12
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: middle + cos(angle) * 150, y: 300 + sin(angle) * 150), mouseButton: .left)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(8))
            }
            print(String(format: "closed, pointer moving over it: %.1f%%", (Bench.cpuSeconds() - start) / 3.4 * 100))
            CGWarpMouseCursorPosition(home)
            NSApp.terminate(nil)
        }
    }
}
