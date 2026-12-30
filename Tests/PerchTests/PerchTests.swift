import CryptoKit
import Foundation
import Testing
@testable import Perch

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func session(_ pid: pid_t, _ agent: Agent, _ state: SessionState, _ path: String?, ago: Double = 60) -> Session {
    var s = Session(pid: pid, agent: agent, sessionId: "\(pid)", project: "p\(pid)", state: state, startedAt: now)
    if let path { s.edits.add(path, at: now.addingTimeInterval(-ago)) }
    return s
}

@Suite struct CollisionTests {
    @Test func sameFileCrashes() {
        let found = Collision.find(in: [session(1, .claude, .working, "/a/x.ts"), session(2, .codex, .needsYou, "/a/b/../x.ts")], now: now)
        #expect(found.count == 1)
        #expect(found.first?.who == "Claude and Codex")
    }
    @Test func noFalseAlarms() {
        let a = session(1, .claude, .working, "/a/x.ts")
        #expect(Collision.find(in: [a, session(2, .codex, .working, "/b/x.ts")], now: now).isEmpty) // other folder or worktree
        #expect(Collision.find(in: [a, session(2, .codex, .idle, "/a/x.ts")], now: now).isEmpty) // finished
        #expect(Collision.find(in: [a, session(2, .codex, .working, "/a/x.ts", ago: 700)], now: now).isEmpty) // long ago
        #expect(Collision.find(in: [a], now: now).isEmpty)
    }
}

@Suite struct RaceTests {
    private func lane(used: Double, elapsed: Double, observedAgo: Double = 0) -> RaceLane {
        let reset = now.addingTimeInterval(18_000 * (1 - elapsed))
        return RaceLane(Limit(agent: .claude, account: nil, window: 18_000, used: used, resetsAt: reset,
                              observedAt: now.addingTimeInterval(-observedAgo)), now: now)
    }
    @Test func outcomes() {
        #expect(lane(used: 0.3, elapsed: 0.5).outcome == .makesIt)
        #expect(lane(used: 1, elapsed: 0.5).outcome == .empty)
        #expect(lane(used: 0.5, elapsed: 0.05).outcome == .tooEarly)
        // Past its reset, a used-up window is full again with no new report.
        let back = lane(used: 1, elapsed: 1.01, observedAgo: 7_200)
        #expect(back.outcome == .wasReset && back.left == 100 && back.car == 0 && !back.isStale)
        // 80% used at half time lasts 62.5% of the window: 12.5% of 5 hours from now.
        guard case .runsDry(let date) = lane(used: 0.8, elapsed: 0.5).outcome else { Issue.record("should run dry"); return }
        #expect(abs(date.timeIntervalSince(now) - 2250) < 1)
    }
    @Test func staleness() {
        #expect(lane(used: 0.3, elapsed: 0.5, observedAgo: 660).isStale)
        #expect(!lane(used: 0.3, elapsed: 0.5, observedAgo: 60).isStale)
    }
    @Test func idleSessionCannotLowerUsage() {
        func limit(_ used: Double, reset: Double = 0) -> Limit {
            Limit(agent: .claude, account: nil, window: 18_000, used: used, resetsAt: now.addingTimeInterval(reset), observedAt: now)
        }
        #expect(limit(0.6).merged(with: limit(0.4)).used == 0.6)
        #expect(limit(0.6).merged(with: limit(0.02, reset: 18_000)).used == 0.02)
    }
    @Test func missingWindowsAreSkipped() throws {
        let json = #"{"rate_limits":{"seven_day":{"used_percentage":12,"resets_at":1800100000}}}"#
        let status = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let found = Limit.claude(status, account: nil, observedAt: now)
        #expect(found.map(\.name) == ["Claude week"])
        #expect(Limit.claude([:], account: nil, observedAt: now).isEmpty)
    }
}

@Suite struct LogTests {
    @Test func claudeEditsAndPartialLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let stamp = Date().ISO8601Format(.init(includingFractionalSeconds: true))
        let line = #"{"type":"assistant","timestamp":"\#(stamp)","message":{"model":"m","usage":{"input_tokens":5},"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/a/x.ts"}}]}}"#
        try Data(line.prefix(80).utf8).write(to: url)
        var log = ClaudeLog(url: url)
        log.update()
        #expect(log.activity.step == nil)
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        try file.write(contentsOf: Data((line.dropFirst(80) + "\n").utf8))
        log.update()
        #expect(log.activity.step == "Editing x.ts")
        #expect(log.activity.contextTokens == 5)
        #expect(log.edits.files.keys.contains("/a/x.ts"))
    }
}

@Suite struct CodexLogTests {
    private func log(_ lines: [String]) -> CodexLog {
        var log = CodexLog(url: URL(fileURLWithPath: "/nowhere"))
        for line in lines { log.read(Data(line.utf8), folder: "/work") }
        return log
    }
    @Test func followsATurn() {
        let started = #"{"payload":{"type":"task_started"}}"#
        let patch = #"{"payload":{"type":"custom_tool_call","name":"apply_patch"}}"#
        let busy = log([started, patch])
        #expect(busy.state == .working && busy.activity.step == "Editing files")
        #expect(log([started, patch, #"{"payload":{"type":"turn_aborted"}}"#]).state == .idle)
        #expect(log(["not json", "{}"]).state == nil)
    }
    @Test func countsOnlyPatchesThatWorked() {
        func patch(_ worked: Bool) -> String {
            #"{"timestamp":"2027-01-15T08:00:00.000Z","payload":{"type":"patch_apply_end","success":\#(worked),"changes":{"/work/x.ts":{}}}}"#
        }
        #expect(log([patch(true)]).edits.files.keys.contains("/work/x.ts"))
        #expect(log([patch(false)]).edits.files.isEmpty)
    }
}

@Suite struct LongLogTests {
    @Test func looksPastAHugeLastEntry() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let useful = #"{"type":"assistant","message":{"model":"m","usage":{"input_tokens":7},"content":[{"type":"text"}]}}"#
        let huge = #"{"type":"attachment","text":""# + String(repeating: "x", count: 3_000_000) + "\"}"
        try Data("\(useful)\n\(huge)\n".utf8).write(to: url)
        var log = ClaudeLog(url: url)
        log.update()
        #expect(log.activity.step == "Writing a reply" && log.activity.contextTokens == 7)
    }
}

@Suite struct ConnectionTests {
    /// Connects and disconnects, and checks the file comes back byte for byte.
    private func roundTrip(_ settings: String, expected original: String?) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("perch test's \(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let file = config.appendingPathComponent("settings.json")
        try Data(settings.utf8).write(to: file)
        let connection = ClaudeConnection(configDir: config, support: root.appendingPathComponent("support"))
        try connection.connect(helperSource: URL(fileURLWithPath: "/bin/cat"))
        #expect(connection.isConnected)
        #expect(try String(contentsOf: connection.backup, encoding: .utf8) == settings)
        #expect(try String(contentsOf: connection.folder.appendingPathComponent("command"), encoding: .utf8) == original ?? "")
        try connection.connect(helperSource: URL(fileURLWithPath: "/bin/cat")) // twice must not wrap itself
        try connection.disconnect()
        #expect(try String(contentsOf: file, encoding: .utf8) == settings)
        #expect(throws: (any Error).self) { try connection.disconnect() }
    }
    @Test func keepsEverythingElse() throws {
        try roundTrip("{\n  \"z\": [1, {\"command\": \"no\"}],\n\n  \"statusLine\" : { \"padding\":0, \"command\" :\"a \\\"b\\\" 'c' {}\" , \"type\":\"command\"},\n  \"b\": \"}\"\n}\n",
                      expected: "a \"b\" 'c' {}")
    }
    @Test func worksWithoutStatusLine() throws {
        try roundTrip("{\n  \"a\": 1\n}\n", expected: nil)
    }
    @Test func refusesBrokenFiles() {
        #expect(throws: (any Error).self) { try SettingsText.setCommand("x", in: "{ // comment\n}") }
        #expect(throws: (any Error).self) { try SettingsText.setCommand("x", in: "{\"statusLine\": null}") }
    }
}

@Suite struct RecapTests {
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
    private func lane(_ steps: [(Double, SessionState?)]) -> RecapLane? {
        var history = ActivityHistory()
        for (minute, state) in steps { history.note(state.map { [session(1, .claude, $0, nil)] } ?? [], at: at(minute)) }
        return history.recap(from: at(0), to: at(100))?.lanes.first
    }
    @Test func outcomes() {
        #expect(lane([(-10, .working), (50, .idle)])?.outcome == .finished(at(50)))
        #expect(lane([(-10, .working), (50, .idle)])?.finish == 0.5)
        #expect(lane([(10, .working), (60, .needsYou)])?.outcome == .waiting(at(60)))
        #expect(lane([(10, .working)])?.outcome == .working)
        #expect(lane([(10, .working), (30, nil)])?.outcome == .closed(at(30)))
    }
    @Test func countsOnlyFilesEditedWhileAway() {
        var history = ActivityHistory()
        var agent = session(1, .claude, .working, nil)
        agent.edits.add("/before.ts", at: at(-3))
        agent.edits.add("/during.ts", at: at(20))
        history.note([agent], at: at(-5))
        #expect(history.recap(from: at(0), to: at(100))?.lanes.first?.files == 1)
    }
    @Test func forgetsAgentsADayAfterTheyClose() {
        var history = ActivityHistory()
        history.note([session(1, .claude, .working, nil)], at: at(0))
        history.note([], at: at(10))
        history.note([], at: at(10 + 24 * 60 - 1))
        #expect(history.all.count == 1)
        history.note([], at: at(10 + 24 * 60))
        #expect(history.all.isEmpty)
    }
    @Test func summaryPutsWaitingFirst() {
        var history = ActivityHistory()
        history.note([session(1, .claude, .working, nil), session(2, .codex, .working, nil), session(3, .claude, .working, nil)], at: at(10))
        history.note([session(1, .claude, .idle, nil), session(2, .codex, .needsYou, nil), session(3, .claude, .working, nil)], at: at(50))
        let recap = history.recap(from: at(0), to: at(100))
        #expect(recap?.summary == "1 waiting, 1 finished, 1 still working")
        #expect(recap?.lanes.map(\.session.pid) == [2, 1, 3])
    }
    @Test func quietAgentsAreLeftOut() {
        #expect(lane([(-10, .idle)]) == nil)
        #expect(lane([(-10, .running)]) == nil)
        #expect(lane([(-30, .working), (-5, .idle)]) == nil) // finished before you left
        #expect(lane([(-30, .working), (-5, nil)]) == nil)
    }
}

@Suite struct LicenseTests {
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    private func make(device: String = "mac-1", issued: Double = 0, days: Double = 14) throws -> String {
        let start = now.timeIntervalSince1970 + issued
        let json = #"{"v":1,"device":"\#(device)","email":"a@b.c","issued":\#(Int(start)),"expires":\#(Int(start + days * 86_400))}"#
        return "\(Data(json.utf8).base64URL).\(try key.signature(for: Data(json.utf8)).base64URL)"
    }
    private func check(_ text: String, device: String = "mac-1", after days: Double = 0) -> License? {
        License.verify(text, publicKey: publicKey, device: device, now: now.addingTimeInterval(days * 86_400))
    }

    @Test func acceptsOnlyOurLicenseForThisMacInDate() throws {
        let license = try make()
        #expect(check(license) != nil)
        #expect(check(license, after: 13.9) != nil)
        #expect(check(license, after: 14.1) == nil)
        #expect(check(license, device: "mac-2") == nil)
        #expect(check(try make(issued: 3 * 86_400)) == nil) // the clock was turned back
        #expect(check("") == nil)
        #expect(check("a.b.c") == nil)
    }
    @Test func rejectsEdits() throws {
        let signature = try make().split(separator: ".")[1]
        let forged = try make(days: 30).split(separator: ".")[0]
        #expect(check("\(forged).\(signature)") == nil)
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(License.verify(try make(), publicKey: other, device: "mac-1", now: now) == nil)
    }
}

@Suite struct SkillTests {
    @Test func readsTheFormsSkillsUse() {
        #expect(SkillLibrary.frontMatter("---\nname: pdf\ndescription: Read: PDFs\n---\nname: no") == ["name": "pdf", "description": "Read: PDFs"])
        #expect(SkillLibrary.frontMatter("---\ndescription: >-\n  One\n  two.\nname: x\n---")["description"] == "One two.")
        #expect(SkillLibrary.frontMatter("---\ndescription: \"Say \\\"hi\\\"\"\n---")["description"] == "Say \"hi\"")
        #expect(SkillLibrary.frontMatter("# No front matter").isEmpty)
    }
    @Test func readsWindowsLineEndings() {
        #expect(SkillLibrary.frontMatter("---\r\nname: pdf\r\ndescription: |\r\n  One\r\n  two.\r\n---\r\n") == ["name": "pdf", "description": "One two."])
    }
    @Test func survivesFrontMatterThatNeverEnds() {
        #expect(SkillLibrary.frontMatter("---\nname: 'it''s'") == ["name": "it's"])
        #expect(SkillLibrary.frontMatter("---").isEmpty)
    }
    @Test func findsEachSkillOnce() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func add(_ path: String, _ text: String) throws {
            let file = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try add(".claude/skills/b/SKILL.md", "---\nname: beta\n---")
        try add("work/.claude/skills/a/SKILL.md", "no name here")
        try add("on/skills/c/SKILL.md", "---\nname: gamma\n---")
        try add("off/skills/d/SKILL.md", "---\nname: delta\n---")
        try add(".claude/settings.json", #"{"enabledPlugins":{"on@m":true,"off@m":false}}"#)
        try add(".claude/plugins/installed_plugins.json", #"{"plugins":{"on@m":[{"installPath":"\#(home.path)/on"}],"off@m":[{"installPath":"\#(home.path)/off"}]}}"#)
        try add(".codex/skills/e/SKILL.md", "---\nname: epsilon\n---")
        var one = session(1, .claude, .working, nil)
        one.folder = home.appendingPathComponent("work").path
        let skills = SkillLibrary.load(sessions: [one, one], home: home, claudeFolders: [home.appendingPathComponent(".claude")])
        #expect(skills.map(\.name) == ["a", "beta", "epsilon", "gamma"])
        #expect(skills.map(\.source) == ["p1", "Personal", "Personal", "on"])
    }
}

@Suite struct AppAgentTests {
    @Test func codexOutsideATerminal() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent(".codex/sessions/2026/12/12")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("rollout-1.jsonl")
        try Data("""
        {"type":"session_meta","payload":{"id":"1","cwd":"/work/spool"}}
        {"type":"event_msg","payload":{"type":"task_started"}}
        {"type":"response_item","payload":{"type":"function_call","name":"shell"}}

        """.utf8).write(to: file)
        let source = AppAgentSource(home: home) { _ in }
        source.isCodexAlive = { true }
        source.findRecentLogs()
        let found = source.sessions()
        #expect(found.map(\.project) == ["spool"] && found.first?.state == .working && found.first?.stepText == "Running a command")
        // Silent for minutes, then gone after half an hour.
        #expect(source.sessions(now: Date().addingTimeInterval(400)).first?.state == .idle)
        #expect(source.sessions(now: Date().addingTimeInterval(1_900)).isEmpty)
    }
    @Test func antigravityCommandBorrowsItsStateFromItsChats() {
        func chat(_ state: SessionState) -> Session { Session(pid: 0, agent: .antigravity, sessionId: "c", project: "Antigravity", state: state, startedAt: now) }
        let one = session(5, .antigravity, .running, nil), two = session(6, .antigravity, .running, nil)
        #expect(AppAgentSource.fill([one], from: [chat(.working)]).map(\.state) == [.working])
        #expect(AppAgentSource.fill([one], from: []).map(\.state) == [.running])
        #expect(AppAgentSource.fill([one, two], from: [chat(.working)]).map(\.state) == [.running, .running]) // cannot tell which
    }
    @Test func antigravityWorksWhileItsChatKeepsChanging() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent(".gemini/antigravity-cli")
        func write(_ path: String, ago: Double) throws {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: file.path)
        }
        let source = AppAgentSource(home: home) { _ in }
        try write("conversations/abc.pb", ago: 6)
        source.findRecentLogs()
        #expect(source.sessions().isEmpty) // touched once, such as when it is opened
        try write("brain/abc/task.md", ago: 1)
        source.findRecentLogs()
        #expect(source.sessions().map(\.state) == [.working]) // two files, one chat
        #expect(source.sessions(now: Date().addingTimeInterval(60)).map(\.state) == [.idle])
    }
    @MainActor @Test func soundsAreValidFiles() {
        let data = Sounds.wave([(440, 0), (660, 0.1)])
        #expect(data.prefix(4) == Data("RIFF".utf8) && data.count == 44 + Int(0.6 * 44_100) * 2)
    }
}
