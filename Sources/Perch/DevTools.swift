import AppKit
import SwiftUI

/// Made-up sessions, for trying the interface without running five agents.
@MainActor
final class Demo {
    private var timer: Timer?
    private var beat = 0

    init(_ controller: NotchController) {
        controller.update(Demo.sessions(beat: 0))
        controller.update(limits: Demo.limits())
        timer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: true) { [weak self, weak controller] _ in
            MainActor.assumeIsolated {
                guard let self, let controller else { return }
                self.beat += 1
                controller.update(Demo.sessions(beat: self.beat))
            }
        }
    }

    static func sessions(beat: Int) -> [Session] {
        func make(_ pid: pid_t, _ agent: Agent, _ project: String, _ state: SessionState, _ step: String?,
                  _ kind: Activity.Kind, _ model: String?, _ tokens: Int?) -> Session {
            Session(pid: pid, agent: agent, sessionId: "\(pid)", project: project, state: state,
                    startedAt: Date(timeIntervalSince1970: Double(pid)),
                    activity: Activity(step: step, kind: kind, model: model, contextTokens: tokens))
        }
        let steps: [(String, Activity.Kind)] = [("Reading router.py", .searching), ("Editing router.py", .writing),
                                                ("Run the test suite", .running), ("Thinking", .thinking)]
        let (step, kind) = steps[beat % 4]
        let claude: SessionState = [.working, .working, .needsYou, .working][beat % 4]
        let codex: SessionState = beat % 4 == 3 ? .idle : .working
        var list = [
            make(1, .claude, "recall", claude, step, kind, "claude-opus-5-5", 96_000 + beat * 1_000),
            make(2, .codex, "spool", codex, "Running a command", .running, nil, 41_000),
            make(3, .gemini, "api-docs", .running, nil, .thinking, nil, nil),
            make(4, .cursor, "landing", .running, nil, .thinking, nil, nil),
            make(5, .claude, "perch", .idle, nil, .thinking, "claude-sonnet-5-5", 12_000),
        ]
        if (1...3).contains(beat % 8) {
            let path = "/demo/recall/auth.ts"
            for index in 0...1 { list[index].edits.add(path, at: Date()) }
        }
        return list.sorted(by: Session.inDisplayOrder)
    }

    /// Ninety minutes away, with one agent finishing, one waiting, one closing, and one still going.
    static func recap(now: Date = Date()) -> Recap {
        var history = ActivityHistory()
        let left = now.addingTimeInterval(-90 * 60)
        func agent(_ pid: pid_t, _ agent: Agent, _ project: String, _ state: SessionState, files: Int = 0) -> Session {
            var session = Session(pid: pid, agent: agent, sessionId: "\(pid)", project: project, state: state,
                                  startedAt: left.addingTimeInterval(Double(pid)))
            for index in 0..<files { session.edits.add("/demo/\(project)/\(index)", at: left) }
            return session
        }
        func at(_ minute: Double, _ a: SessionState, _ b: SessionState, _ c: SessionState, closed: Bool = false) {
            var list = [agent(1, .claude, "recall", a, files: 7), agent(2, .codex, "spool", b, files: 3),
                        agent(3, .claude, "perch", c, files: 12)]
            if !closed { list.append(agent(4, .codex, "api-docs", .working, files: 1)) }
            history.note(list, at: left.addingTimeInterval(minute * 60))
        }
        at(0, .working, .working, .working)
        at(22, .needsYou, .working, .working)
        at(30, .working, .working, .working, closed: true)
        at(48, .working, .idle, .working, closed: true)
        at(66, .needsYou, .idle, .working, closed: true)
        return history.recap(from: left, to: now)!
    }

    /// A second Mac, and a teammate's.
    static func macs(now: Date = Date()) -> [RemoteMac] {
        let t = now.timeIntervalSince1970
        func agent(_ key: String, _ agent: String, _ project: String, _ title: String?, _ state: String, files: Int, from start: Double, _ changes: [(Double, String)]) -> String {
            let steps = ([(start, "working")] + changes).map { "[\(t - $0.0 * 60),\"\($0.1)\"]" }.joined(separator: ",")
            let name = title.map { "\"\($0)\"" } ?? "null"
            return #"{"key":"\#(key)","agent":"\#(agent)","project":"\#(project)","model":null,"title":\#(name),"state":"\#(state)","files":\#(files),"tokens":52000,"startedAt":\#(t - start * 60),"endedAt":null,"changes":[\#(steps)]}"#
        }
        func mac(_ id: String, _ model: String, _ email: String, me: Bool, this: Bool = false, _ sessions: [String]) -> String {
            #"{"device":"\#(id)","model":"\#(model)","email":"\#(email)","is_me":\#(me),"is_this":\#(this),"seen":\#(t),"sessions":[\#(sessions.joined(separator: ","))]}"#
        }
        let json = "[" + [
            mac("a", "Mac mini", "you@acme.co", me: true, [agent("1", "claude", "nightly-evals", nil, "working", files: 4, from: 70, []),
                                                           agent("2", "codex", "ios-app", nil, "idle", files: 9, from: 85, [(30, "idle")])]),
            mac("b", "MacBook Pro", "ana@acme.co", me: false, [agent("3", "claude", "billing", "Fix invoice rounding", "needsYou", files: 3, from: 60, [(12, "needsYou")]),
                                                               agent("4", "cursor", "website", "New pricing page", "working", files: 6, from: 40, [])]),
            mac("c", "MacBook Air", "ben@acme.co", me: false, [agent("5", "codex", "data-sync", nil, "working", files: 2, from: 25, [])]),
        ].joined(separator: ",") + "]"
        return (try? JSONDecoder().decode([RemoteMac].self, from: Data(json.utf8))) ?? []
    }

    static let skills: [Skill] = [
        ("api-design", "Design endpoints with clear errors and paging", Agent.claude, "Personal"),
        ("brand-voice", "Write copy the way this company talks", .claude, "landing"),
        ("changelog", "Turn merged pull requests into release notes", .codex, "Personal"),
        ("db-migrations", "Write migrations that are safe to run twice", .claude, "recall"),
        ("fix-flaky-tests", "Find why a test fails only sometimes", .codex, "spool"),
        ("motion", "Build animations that can be interrupted", .claude, "Personal"),
        ("pdf", "Read, fill and merge PDF files", .claude, "documents"),
        ("review-pr", "Check a diff for bugs before it merges", .codex, "Personal"),
        ("seo-audit", "Find what search engines cannot read", .claude, "landing"),
        ("slides", "Make a deck from an outline", .claude, "documents"),
        ("swift-style", "Write Swift the way the language wants", .claude, "perch"),
        ("threat-model", "List how a feature could be misused", .codex, "Personal"),
        ("write-tests", "Add tests for behavior, not for lines", .codex, "spool"),
    ].map { Skill(name: $0.0, detail: $0.1, agent: $0.2, source: $0.3, file: URL(fileURLWithPath: "/demo/\($0.0)/SKILL.md")) }

    /// A finished agent with something to show for it.
    static func finished() -> Session {
        var session = sessions(beat: 0).first { $0.project == "perch" }!
        session.turn.message = "The retry logic now backs off, and gives up after **5 tries**. I also moved the timeout into `config.ts`, so you can change it without touching the client."
        for (file, change) in [("client.ts", (42, 18)), ("config.ts", (6, 0)), ("client.test.ts", (36, 2))] { session.turn.edited(file, change) }
        session.turn.ran("npm test", worked: true)
        return session
    }

    static func approval(_ tool: String, _ input: String) -> Approval {
        Approval(Data(#"{"session_id":"1","cwd":"/demo/recall","tool_name":"\#(tool)","tool_input":\#(input)}"#.utf8))!
    }

    static func wrap() -> Wrap {
        Wrap(span: .day, usage: .init(agents: ["claude": 15_300, "codex": 6_200, "gemini": 1_900], projects: ["recall": 12_000], files: 64, finished: 11), showsProject: true)
    }

    static func limits(now: Date = Date()) -> [Limit] {
        func make(_ agent: Agent, _ account: String?, _ hours: Double, used: Double, elapsed: Double, age: Double = 0) -> Limit {
            Limit(agent: agent, account: account, window: hours * 3600, used: used,
                  resetsAt: now.addingTimeInterval(hours * 3600 * (1 - elapsed)), observedAt: now.addingTimeInterval(-age))
        }
        return [make(.claude, "Max", 5, used: 0.62, elapsed: 0.44), make(.claude, "Ultra", 168, used: 0.12, elapsed: 0.5),
                make(.codex, "Pro", 5, used: 0.36, elapsed: 0.7), make(.codex, "Plus", 168, used: 1, elapsed: 0.82)]
    }
}

/// Saves pictures of this app's own window. A process may capture its own
/// windows without screen recording permission.
@MainActor
enum Snapshot {
    /// Each card, and the closed notch with the bird in each mood.
    private static func writeCards(to folder: URL, at screenY: CGFloat, look: Look) {
        func picture(_ name: String, isOpen: Bool = true, _ prepare: (NotchModel) -> Void) {
            let model = NotchModel()
            model.sessions = Demo.sessions(beat: 0)
            let window = NSPanel(contentRect: NSRect(origin: CGPoint(x: 40, y: screenY), size: NotchModel.canvas),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.appearance = look.appearance
            window.contentView = NSHostingView(rootView: NotchView(model: model, actions: NotchActions()).background(Color(white: 0.55)))
            window.orderFrontRegardless()
            prepare(model)
            run(0.3)
            if isOpen { model.mode = .open }
            run(1.2)
            save(window, to: folder.appendingPathComponent("\(name)\(look == .light ? "-light" : "").png"))
            window.orderOut(nil)
        }
        let command = Demo.approval("Bash", #"{"command":"git push origin main --force-with-lease","description":"Push the rebased branch"}"#)
        let edit = Demo.approval("Edit", #"{"file_path":"/demo/recall/auth.ts","old_string":"const ttl = 60\nreturn ttl","new_string":"const ttl = 15 * 60\nreturn ttl"}"#)
        picture("approval") { $0.approvals = [command, edit]; $0.card = .approval(command) }
        picture("approval-edit") { $0.approvals = [edit]; $0.card = .approval(edit) }
        picture("finished") { $0.card = .finished(Demo.finished()) }
        picture("resume") { $0.card = .resume(Demo.finished()) }
        picture("wrap") { $0.card = .wrap(Demo.wrap()) }
        picture("full") { model in
            let finished = Demo.finished()
            model.sessions = model.sessions.map { $0.id == finished.id ? finished : $0 }
            model.lanes = RaceLane.race(Demo.limits(), first: .codex, count: NotchModel.maxLanes)
            model.best = BestAccount(agent: .claude, account: "Ultra", left: 88)
            model.shares = [model.sessions[0].id: "40% of 5h"]
            model.stuck = [model.sessions[1].id: "Failed 3 times in a row"]
        }
        let question = Demo.approval("AskUserQuestion", #"{"questions":[{"question":"Where should the sessions be stored?","header":"Storage","multiSelect":false,"options":[{"label":"Postgres","description":"Already in the stack, survives restarts"},{"label":"Redis","description":"Faster, but one more thing to run"},{"label":"In memory","description":"Fine for now, lost on every deploy"}]}]}"#)
        picture("question") { $0.approvals = [question]; $0.card = .approval(question) }
        let plan = Demo.approval("ExitPlanMode", ###"{"plan":"## Move sessions to Postgres\n\n1. Add a `sessions` table with an index on **expires_at**\n2. Write through to both stores for one release\n\n### Risks\n- Old cookies stop working\n- The migration locks `users` for about a second\n\n```\nnpm run migrate\n```"}"###)
        picture("plan") { $0.approvals = [plan]; $0.card = .approval(plan) }
        picture("composer") { model in
            model.reachable = Set(model.sessions.map(\.id))
            model.queued = [model.sessions[0].id: ["Then write the changelog"]]
            model.lanes = RaceLane.race(Demo.limits(), first: .claude, count: 2)
        }
        picture("composer-typed") { model in
            model.reachable = Set(model.sessions.map(\.id))
            (model.target, model.draft) = (.ready, "Commit what you have and stop")
            model.pet = .cat
        }
        picture("composer-new") { $0.folders = ["/demo/landing"]; $0.draft = "Make the hero shorter"; $0.mainAgent = .codex }
        for pet in Pet.allCases where pet != .nobody { picture("pet-\(pet.rawValue)", isOpen: false) { $0.pet = pet } }
        picture("no-antigravity") { $0.mainAgent = .antigravity; $0.lanes = Array(RaceLane.race(Demo.limits()).prefix(2)) }
        for (name, count, isLow) in [("bird-working", 5, false), ("bird-panic", 5, true), ("bird-asleep", 1, false)] {
            picture(name, isOpen: false) { model in
                model.pet = .bird
                if count == 1 { model.sessions = [Demo.finished()] }
                if isLow { model.lanes = RaceLane.race(Demo.limits()); model.mainAgent = .codex }
            }
        }
        picture("peek-approval", isOpen: false) { $0.alert = .approval(command); $0.mode = .peek }
        picture("peek-stuck", isOpen: false) { $0.alert = .stuck($0.sessions[0], "Quiet for 12 min"); $0.mode = .peek }
        try? WrapPicture.png(Demo.wrap())?.write(to: folder.appendingPathComponent("wrap-shared.png"))
    }

    static func write(to folder: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let screenY = (NSScreen.main?.frame.midY ?? 400) - NotchModel.canvas.height / 2
        for look in [Look.dark, .light] { writeCards(to: folder, at: screenY, look: look) }
        if arguments.contains("--cards") { return }
        for (name, mode, beat, count) in [("collapsed", NotchModel.Mode.collapsed, 0, 5), ("peek", .peek, 2, 5), ("crash", .peek, 1, 5),
                                          ("open", .open, 2, 5), ("recap", .open, 0, 5), ("empty", .open, 0, 0)] {
            let model = NotchModel()
            model.sessions = Array(Demo.sessions(beat: beat).prefix(count))
            if name == "open" {
                model.collision = Collision.find(in: model.sessions).first
                model.lanes = RaceLane.race(Demo.limits())
            }
            if name == "empty" { model.isClaudeConnected = false }
            if name == "recap" {
                model.recap = Demo.recap()
                model.showsRecap = true
            }
            let view = NSHostingView(rootView: NotchView(model: model, actions: NotchActions()).background(Color(white: 0.55)))
            let window = NSPanel(contentRect: NSRect(origin: CGPoint(x: 40, y: screenY), size: NotchModel.canvas),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.contentView = view
            window.appearance = Look.dark.appearance
            window.orderFrontRegardless()
            run(0.3)
            model.alert = model.sessions.first.map(Alert.session)
            if name == "crash" { model.alert = Collision.find(in: model.sessions).first.map(Alert.crash) }
            model.mode = mode
            if mode != .collapsed {
                for frame in 1...(mode == .peek ? 14 : 5) {
                    run(mode == .peek ? 0.02 : 0.05)
                    save(window, to: folder.appendingPathComponent("\(name)-\(frame).png"))
                }
            }
            run(1.2)
            save(window, to: folder.appendingPathComponent("\(name).png"))
            if name == "recap" {
                model.isSettled = true
                for frame in 1...5 {
                    run(1.4)
                    save(window, to: folder.appendingPathComponent("replay-\(frame).png"))
                }
            }
            if name == "open" {
                model.selectedRow = 0
                run(0.4)
                model.selectedRow = 2
                for frame in 1...5 {
                    run(0.035)
                    save(window, to: folder.appendingPathComponent("slide-\(frame).png"))
                }
            }
            window.orderOut(nil)
        }
    }

    private static func run(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    private static func save(_ window: NSWindow, to url: URL) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        // 8 = only this window, 1 = without its frame.
        guard let image = capture(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else {
            print("could not capture \(url.lastPathComponent)")
            return
        }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Uses the real pointer, as a person would: onto the notch, down the agents,
/// to the Skills tab, down the skills, and away. Then puts it back.
@MainActor
enum HoverTest {
    static func run(_ controller: NotchController) {
        guard let screen = NSScreen.main else { return }
        let home = CGEvent(source: nil)?.location ?? .zero, middle = screen.frame.width / 2
        let model = controller.model, top = model.notch.height + NotchModel.headerHeight
        var place = CGPoint(x: middle, y: 400)
        controller.followsPointer = true

        @MainActor func glide(_ x: CGFloat, _ y: CGFloat) async {
            let start = place, end = CGPoint(x: middle + x, y: y)
            for step in 1...24 {
                let part = CGFloat(step) / 24
                place = CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
                CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: .left)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(10))
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        func check(_ name: String, _ isRight: Bool) { print("\(isRight ? "ok  " : "FAIL") \(name)") }

        Task {
            try? await Task.sleep(for: .seconds(1.5))
            await glide(0, 10)
            check("opens on the notch", model.isOpen)
            for row in 0..<4 { await glide(0, top + (CGFloat(row) + 0.5) * NotchModel.rowHeight) }
            check("lights each agent in turn: \(Pointer.shared.litRows)", Set(0...3).isSubset(of: Pointer.shared.litRows))
            model.tab = .skills
            await glide(0, top + 20)
            Pointer.shared.litRows = []
            for row in 0..<4 { await glide(0, top + NotchModel.skillFilterHeight + (CGFloat(row) + 0.5) * 42) }
            check("lights each skill in turn: \(Pointer.shared.litRows)", Set(0...3).isSubset(of: Pointer.shared.litRows))
            check("stays open inside", model.isOpen)
            await glide(0, 760)
            try? await Task.sleep(for: .milliseconds(400))
            check("closes outside", !model.isOpen)
            CGWarpMouseCursorPosition(home)
            NSApp.terminate(nil)
        }
    }
}

/// Answers the first permission request that reaches a socket. With `--settings`, a real
/// Claude session can be pointed at it without touching anyone's own settings.
enum AnswerTest {
    nonisolated(unsafe) private static var server: ApprovalServer!
    /// `first` picks the first option of every question, and `revise` sends a plan back.
    static func run(socket: String, answer: String) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        server = ApprovalServer(path: socket, onAsk: { approval in
            print("\(approval.title) [\(approval.project)] \(approval.detail)")
            let reply: Approval.Answer = switch answer {
            case "allow": approval.agreeing
            case "first": approval.choosing(Dictionary(uniqueKeysWithValues: approval.questions.map { ($0.text, $0.options[0].label) }))
            case "revise": Approval.revising("Put the word BANANA in the title")
            default: .deny
            }
            server.answer(approval.id, reply)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
        }, onGone: { _ in print("gone") })
        server.start()
        dispatchMain()
    }
}

/// The bird in the real notch: six seconds of each mood, for two minutes. No alerts or sounds.
@MainActor
enum BirdDemo {
    static func run(_ controller: NotchController) {
        let model = controller.model
        Task {
            model.pet = .bird
            for turn in 0..<20 {
                let mood = turn % 3
                var agents = Demo.sessions(beat: 0)
                if mood == 1 { for index in agents.indices { agents[index].state = .idle } }
                model.lanes = mood == 2 ? [RaceLane(Limit(agent: .claude, account: nil, window: 18_000, used: 0.95, resetsAt: Date().addingTimeInterval(6_000), observedAt: Date()))] : []
                model.sessions = agents
                try? await Task.sleep(for: .seconds(6))
            }
            NSApp.terminate(nil)
        }
    }
}

/// Closes from the keyboard and films what is on screen where the logos sit, since a window
/// can be "on screen" with nothing drawn in it. Then presses a key, which the app in front should get.
@MainActor
enum BlinkTest {
    private final class Film: @unchecked Sendable { var isOn = true; let start = Date(); var frames: [(ms: Int, black: Int, bright: Int)] = [] }
    static func run(_ controller: NotchController) {
        let window = NSApp.windows.max { $0.frame.height < $1.frame.height }!, number = CGWindowID(window.windowNumber), model = controller.model
        controller.followsPointer = false
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Capture.self)
        Task {
            func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            await wait(0.5)
            model.pet = .nobody
            controller.update(Demo.sessions(beat: 0)); await wait(0.5)
            let screen = NSScreen.screens[0].frame, lip = NotchModel.lipHeight, width = model.notch.width
            let area = CGRect(x: window.frame.midX - width / 2, y: screen.height - window.frame.maxY + model.notch.height, width: width, height: lip)
            var blanks: [Int] = []
            for _ in 1...25 {
                do {
                    controller.toggleFromKeyboard()
                    await wait(0.45)
                    let film = Film()
                    Thread.detachNewThread {
                        while film.isOn {
                            let ms = Int(Date().timeIntervalSince(film.start) * 1000)
                            guard let image = capture(area, 8, number, 1)?.takeRetainedValue(), let data = image.dataProvider?.data as Data? else { film.frames.append((ms, 0, 0)); continue }
                            var black = 0, bright = 0
                            for y in stride(from: 0, to: image.height, by: 2) { for x in stride(from: 0, to: image.width, by: 2) {
                                let at = y * image.bytesPerRow + x * 4
                                if data[at + 3] > 200 { black += 1 }
                                if data[at + 3] > 200, max(data[at], data[at + 1], data[at + 2]) > 120 { bright += 1 }
                            } }
                            film.frames.append((ms, black, bright))
                        }
                    }
                    await wait(0.05); controller.toggleFromKeyboard(); await wait(0.45)
                    film.isOn = false; await wait(0.05)
                    let blank = film.frames.filter { $0.black == 0 }
                    if let first = blank.first, let last = blank.last { blanks.append(last.ms - first.ms) }
                }
            }
            print("blank in \(blanks.count) of 25 closes, for \(blanks) ms")
            // Only into the small window made for this test, never into someone's work.
            guard NSWorkspace.shared.frontmostApplication?.localizedName == "front" else { print("no test window in front, so no key pressed"); return NSApp.terminate(nil) }
            for isDown in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 7, keyDown: isDown)?.post(tap: .cghidEventTap) }
            await wait(0.5)
            NSApp.terminate(nil)
        }
    }
}

/// Types into the message box and films it. The same letter again and again must never move
/// up or down, not even for one frame.
@MainActor
enum TypeTest {
    private static let typeStart = 102
    private final class Film: @unchecked Sendable { var isOn = true; var images: [CGImage] = [] }
    static func run(_ controller: NotchController, to folder: URL?) {
        let window = NSApp.windows.max { $0.frame.height < $1.frame.height }!, number = CGWindowID(window.windowNumber), model = controller.model
        controller.followsPointer = false
        controller.messenger.canType = { _ in true }
        LineField.caret = .systemPink
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Capture.self)
        Task {
            func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            func key(_ code: UInt16, _ text: String) async {
                guard let window = NSApp.windows.first(where: \.isKeyWindow) else { return }
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) { NSApp.postEvent(event, atStart: false) }
                }
                await wait(0.09)
            }
            await wait(0.5)
            controller.update(Demo.sessions(beat: 0)); controller.update(limits: Demo.limits()); await wait(0.5)
            controller.toggleFromKeyboard(); await wait(0.8)
            for _ in 0..<4 { await key(7, "x") }
            let screen = NSScreen.screens[0].frame
            let top = screen.height - window.frame.maxY + model.notch.height + NotchModel.headerHeight + CGFloat(model.rows.count) * NotchModel.rowHeight
            let box = CGRect(x: window.frame.midX - 200, y: top - 20, width: 400, height: NotchModel.composerHeight + 40)
            let film = Film()
            Thread.detachNewThread { while film.isOn { if let image = capture(box, 8, number, 1)?.takeRetainedValue() { film.images.append(image) } } }
            for letter in String(repeating: "please fix the login page ", count: 4) { await key(0, String(letter)) }
            film.isOn = false; await wait(0.1)
            film.images.removeFirst(film.images.count / 3) // until a tall and a deep letter are there to stay
            var seen: [String: Int] = [:], order: [String] = []
            for (index, image) in film.images.enumerated() {
                guard let data = image.dataProvider?.data as Data? else { continue }
                let scale = image.width / 400
                // Between the name and the button.
                func extent(_ xs: Range<Int>, _ floor: UInt8) -> String {
                    var first = -1, last = -1
                    for y in 22 * scale..<(image.height - 22 * scale) {
                        // Its green part, which a pink caret has little of.
                        if xs.contains(where: { x in data[y * image.bytesPerRow + x * 4 + 1] > floor }) { if first < 0 { first = y }; last = y }
                    }
                    return "\(first)-\(last)"
                }
                let name = extent((typeStart * scale)..<((typeStart + 250) * scale), 190)
                if seen[name] == nil { order.append(name) }; if index % 250 == 0 || seen[name] == nil { if let folder { try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("type-\(index)-\(name).png")) } }
                seen[name, default: 0] += 1
            }
            print("\(film.images.count) frames; rows the letters cover:", order.map { "\($0) x\(seen[$0]!)" }.joined(separator: ", "))
            NSApp.terminate(nil)
        }
    }
}

/// Goes through the cards and the keyboard with made-up agents. Leave the mouse and keyboard alone.
@MainActor
enum CardTest {
    static func run(_ controller: NotchController) {
        let model = controller.model
        func check(_ name: String, _ isRight: Bool) { print("\(isRight ? "ok  " : "FAIL") \(name)") }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ text: String = "") async {
            guard let window = NSApp.windows.first(where: \.isKeyWindow) else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
                if let event { NSApp.postEvent(event, atStart: false) }
            }
            await wait(0.2)
        }
        controller.followsPointer = false
        var answers: [String] = []
        // Someone using the Mac meanwhile takes the keyboard back, which closes the panel as it should.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let type = NSApp.currentEvent.map { "\($0.type.rawValue)" } ?? "none"
                print("     keyboard left: open \(controller.model.isOpen), front \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing"), event \(type)")
            }
        }
        controller.onAnswer = { approval, answer in answers.append("\(approval.detail) \(answer)") }
        var agents = Demo.sessions(beat: 0)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task {
            await wait(1)
            controller.update(agents)
            let one = Demo.approval("Bash", #"{"command":"one"}"#), two = Demo.approval("Bash", #"{"command":"two"}"#), three = Demo.approval("Bash", #"{"command":"three"}"#)
            [one, two, three].forEach(controller.asked)
            check("a request drops from the notch", model.mode == .peek && model.alert == .approval(three))
            controller.toggleFromKeyboard(); await wait(0.5)
            check("opens on the oldest request", model.card == .approval(one))
            check("has the keyboard, and \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing") is still in front",
                  NSApp.windows.contains(where: \.isKeyWindow) && NSWorkspace.shared.frontmostApplication?.processIdentifier == front)
            await key(36)
            check("Return alone allows nothing", answers.isEmpty)
            await key(36, .command)
            check("Command-Return allows, and the next one shows", answers == ["one allow"] && model.card == .approval(two))
            controller.withdrawn(two.id); await wait(0.2)
            check("one answered in the terminal goes away", model.card == .approval(three) && model.approvals.count == 1)
            await key(51, .command); await wait(0.5)
            check("Command-Delete denies, and the panel closes", answers.last == "three deny" && !model.isOpen)
            check("the keyboard is given back", !NSApp.windows.contains(where: \.isKeyWindow))

            let done = Demo.finished(), index = agents.firstIndex { $0.id == done.id }!
            agents[index] = done; agents[index].state = .working; controller.update(agents)
            agents[index] = done; controller.update(agents); await wait(0.2)
            controller.open(); await wait(0.5)
            if model.card != .finished(done) { print("     card \(String(describing: model.card).prefix(300)), alert \(String(describing: model.alert).prefix(120)), open \(model.isOpen)") }
            check("opening on a finish shows what was done", model.card == .finished(done))
            controller.close(); await wait(0.6)
            controller.toggleFromKeyboard(); await wait(0.4)
            check("starts on the first agent", model.card == nil && model.selectedRow == 0)
            for _ in 0..<9 { await key(125) }
            check("the arrows stop at the last one: \(model.selectedRow.map(String.init) ?? "none") of \(model.rows.count), key \(NSApp.windows.contains(where: \.isKeyWindow)), card \(model.card != nil), tab \(model.tab)", model.selectedRow == model.rows.count - 1)
            let last = model.rows.last!
            await key(124)
            check("the right arrow shows what it did", last.turn.message == nil || model.card == .finished(last))
            await key(53); await key(53); await wait(0.4)
            check("Escape closes", !model.isOpen && model.selectedRow == nil)

            var sent: [String] = []
            controller.messenger.canType = { _ in true }
            controller.messenger.type = { text, session, _ in sent.append("\(session.project): \(text)"); return .sent }
            controller.update(agents); await wait(0.6)
            controller.toggleFromKeyboard(); await wait(0.6)
            await key(4, [], "h"); await key(34, [], "i")
            check("the shortcut leaves you ready to write: \(model.draft)", model.draft == "hi")
            for _ in 0..<9 { await key(125) }
            check("the arrows choose who to, and keep what was written", model.aim == .session(model.rows.last!.id) && model.draft == "hi")
            await key(36, [], "\r"); await wait(0.2)
            check("Return sends it, and stays open: \(sent)", sent == ["\(model.rows.last!.project): hi"] && model.draft.isEmpty && model.isOpen)
            for _ in 0..<9 { await key(126) }
            await key(4, [], "y"); await key(36, [], "\r"); await wait(0.2)
            check("a busy agent gets it later", sent.count == 1 && model.queued[model.rows.first!.id] == ["y"])
            await key(53); await wait(0.4)
            check("Escape closes while writing", !model.isOpen)
            NSApp.terminate(nil)
        }
    }
}

/// Plays the replay with no pointer on it, and checks that it opens, stays, and closes.
@MainActor
enum AwayTest {
    static func run(_ controller: NotchController) {
        controller.play(Demo.recap())
        for (time, expected) in [(1.0, true), (RecapView.duration + 2, true), (RecapView.duration + 7, false)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                print("\(Int(time)) s: \(controller.model.isOpen ? "open" : "closed"), expected \(expected ? "open" : "closed")")
                if !expected { NSApp.terminate(nil) }
            }
        }
    }
}

/// Signs in from the terminal: prints the link, reads the answer from standard
/// input, then checks the license each time Return is pressed.
@MainActor
enum SignInTest {
    static func run(folder: URL) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let account = Account(folder: folder)
        account.openLink = { print($0.absoluteString) }
        account.signIn()
        Task {
            guard let line = await readInput(), let url = URL(string: line) else { exit(1) }
            print(await account.handle(url), account.status)
            while let line = await readInput() {
                if line == "sync" {
                    let sync = Sync(account: account, defaults: UserDefaults(suiteName: "perch.test")!)
                    var history = ActivityHistory()
                    history.note(Array(Demo.sessions(beat: 0).prefix(1)), at: Date().addingTimeInterval(-60))
                    sync.records = { history.all }
                    sync.onChange = { status, team, macs, _ in print(status, team ?? "no team", macs.map { "\($0.name): \($0.records.map(\.session.project))" }.sorted()) }
                    sync.isSharing = true // sends at once
                    try? await Task.sleep(for: .seconds(1.5))
                    UserDefaults.standard.removePersistentDomain(forName: "perch.test")
                    continue
                }
                await account.refresh()
                print(account.status)
            }
            account.signOut()
            try? await Task.sleep(for: .seconds(1))
            print(account.status)
            exit(0)
        }
        dispatchMain()
    }

    private nonisolated static func readInput() async -> String? {
        await withCheckedContinuation { done in DispatchQueue.global().async { done.resume(returning: readLine()) } }
    }
}

/// Opens the real panel over a wallpaper of ours, and saves what the screen shows of both.
@MainActor
enum GlassTest {
    static func run(_ controller: NotchController, to file: URL) {
        guard let screen = NSScreen.main else { return }
        let backdrop = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        backdrop.contentView = NSHostingView(rootView: Image(nsImage: NSImage(contentsOfFile: "Resources/wallpapers/1002.jpg") ?? NSImage()).resizable())
        backdrop.orderFrontRegardless()
        controller.followsPointer = false
        controller.open()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Capture.self)
            // 1 = everything on screen. Without screen recording access, that is only our own windows.
            let area = CGRect(x: screen.frame.midX - 330, y: 0, width: 660, height: 560)
            if let image = capture(area, 1, 0, 0)?.takeRetainedValue() {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
            }
            NSApp.terminate(nil)
        }
    }
}

/// Clicks the real switches in the Macs tab without moving the pointer away,
/// and checks that the panel redraws at once.
@MainActor
enum ToggleTest {
    static func run(_ controller: NotchController, to folder: URL) {
        guard let screen = NSScreen.main else { return }
        let home = CGEvent(source: nil)?.location ?? .zero, model = controller.model
        let y = model.notch.height + NotchModel.headerHeight + 17, left = screen.frame.width / 2 - NotchModel.openWidth / 2
        func mouse(_ type: CGEventType, _ x: CGFloat, _ y: CGFloat) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        func picture(_ name: String) -> Data {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let capture = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Capture.self)
            let window = NSApp.windows.max { $0.frame.height < $1.frame.height }!
            let image = capture(.null, 8, UInt32(window.windowNumber), 1)!.takeRetainedValue()
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
            try? data.write(to: folder.appendingPathComponent("\(name).png"))
            return data
        }
        Task {
            func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
            controller.followsPointer = true
            model.account = .signedIn(email: "you@acme.co")
            (model.macs, model.team) = (Demo.macs(), "Acme")
            await wait(800)
            // In through the notch, as a person would, then down to the switches.
            for step in 0...20 { mouse(.mouseMoved, screen.frame.width / 2, 200 - CGFloat(step) * 9.5); await wait(10) }
            await wait(500)
            model.tab = .macs
            await wait(100)
            for step in 0...30 {
                let part = CGFloat(step) / 30
                mouse(.mouseMoved, screen.frame.width / 2 + (left + 40 - screen.frame.width / 2) * part, 10 + (y - 10) * part)
                await wait(10)
            }
            await wait(400)
            let before = picture("toggle-0")
            for (name, x) in [("toggle-1", left + 40), ("toggle-2", left + 150), ("toggle-3", left + 40)] {
                mouse(.mouseMoved, x, y); await wait(60)
                mouse(.leftMouseDown, x, y); await wait(40); mouse(.leftMouseUp, x, y)
                await wait(350)
                print("\(name): sharing \(model.isSharing), titles \(model.sharesTitles), redrawn \(picture(name) != before)")
            }
            // Keeping one of this Mac's agents private, then changing one's mind.
            let first = model.notch.height + NotchModel.headerHeight + 42 + 21
            mouse(.mouseMoved, left + 150, y); await wait(60)
            if !model.isSharing { mouse(.mouseMoved, left + 40, y); await wait(60); mouse(.leftMouseDown, left + 40, y); await wait(40); mouse(.leftMouseUp, left + 40, y) }
            mouse(.mouseMoved, left + 120, first); await wait(300)
            for name in ["private-1", "private-2"] {
                mouse(.leftMouseDown, left + 120, first); await wait(40); mouse(.leftMouseUp, left + 120, first)
                await wait(300)
                _ = picture(name)
                print("\(name): \(model.privateAgents.count) private")
            }
            // Tabs, caught halfway: left to the first one, then right.
            model.tab = .now; await wait(110); _ = picture("slide-left"); await wait(500)
            model.tab = .skills; await wait(110); _ = picture("slide-right"); await wait(500)
            model.tab = .now; await wait(500)
            model.tab = .macs; await wait(110); _ = picture("slide-macs"); await wait(500)
            model.tab = .now; await wait(500)
            // Changing one's mind faster than a slide takes.
            for tab in [NotchModel.Tab.skills, .macs, .now, .macs, .skills] { model.tab = tab; await wait(70) }
            _ = picture("rapid-moving"); await wait(900); _ = picture("rapid-done")
            model.tab = .now; await wait(500)
            // Held down on a row, then let go elsewhere.
            mouse(.mouseMoved, left + 120, first - 37); await wait(200)
            mouse(.leftMouseDown, left + 120, first - 37); await wait(250); _ = picture("pressed")
            mouse(.leftMouseDragged, left + 120, 20); await wait(60); mouse(.leftMouseUp, left + 120, 20); await wait(100)
            // The replay, from the button to the way back.
            let footer = model.size.height - NotchModel.footerHeight / 2
            mouse(.mouseMoved, left + 320, footer); await wait(200)
            mouse(.leftMouseDown, left + 320, footer); await wait(40); mouse(.leftMouseUp, left + 320, footer)
            await wait(300); mouse(.mouseMoved, left + 318, footer); await wait(2800)
            print("replay: shown \(model.showsRecap), open \(model.isOpen)"); _ = picture("replay")
            let top = model.notch.height + NotchModel.headerHeight / 2
            mouse(.mouseMoved, left + 40, top); await wait(100)
            mouse(.leftMouseDown, left + 40, top); await wait(40); mouse(.leftMouseUp, left + 40, top); await wait(500)
            print("back: replay \(model.showsRecap), open \(model.isOpen), tab \(model.tab)"); _ = picture("back")
            for (name, flow) in [("flow-browser", Flow.browser), ("flow-team", .welcome(email: "you@acme.co", team: "Acme")),
                                 ("flow-free", .welcome(email: "you@acme.co", team: nil)), ("flow-failed", .failed("The site could not be reached. Check your connection."))] {
                model.flow = flow
                await wait(600)
                _ = picture(name)
            }
            // Tabs with little in them.
            model.flow = nil; model.tab = .now; await wait(400)
            (model.account, model.skills) = (.signedOut, Array((model.skills ?? []).prefix(2))); await wait(300)
            model.tab = .macs; await wait(700); _ = picture("macs-signed-out")
            model.tab = .skills; await wait(700); _ = picture("skills-two"); model.tab = .now; await wait(500)
            (model.account, model.syncStatus, model.macs, model.isSharing) = (.signedIn(email: "you@acme.co"), .on, [], false); await wait(300)
            model.tab = .macs; await wait(700); _ = picture("macs-empty")
            UserDefaults.standard.removePersistentDomain(forName: "perch.test")
            CGWarpMouseCursorPosition(home)
            NSApp.terminate(nil)
        }
    }
}
