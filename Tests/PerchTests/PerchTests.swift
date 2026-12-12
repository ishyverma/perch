import Foundation
import Testing
@testable import Perch

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func session(_ pid: pid_t, _ agent: Agent, _ state: SessionState, _ path: String?, ago: Double = 60) -> Session {
    var s = Session(pid: pid, agent: agent, sessionId: "\(pid)", project: "p\(pid)", state: state, startedAt: now)
    if let path { s.edits.add(path, at: now.addingTimeInterval(-ago)) }
    return s
}

@Suite struct RaceTests {
    private func lane(used: Double, elapsed: Double, observedAgo: Double = 0) -> RaceLane {
        let reset = now.addingTimeInterval(18_000 * (1 - elapsed))
        return RaceLane(Limit(agent: .claude, account: nil, window: 18_000, used: used, resetsAt: reset,
                              observedAt: now.addingTimeInterval(-observedAgo)), now: now)
    }
    @Test func outcomes() {
        #expect(lane(used: 0.3, elapsed: 0.5).outcome == .tooEarly)
        #expect(lane(used: 1, elapsed: 0.5).outcome == .empty)
        #expect(lane(used: 0.5, elapsed: 0.05).outcome == .tooEarly)
        // Past its reset, a used-up window is full again with no new report.
        let back = lane(used: 1, elapsed: 1.01, observedAgo: 7_200)
        #expect(back.outcome == .wasReset && back.left == 100 && back.car == 0 && !back.isStale)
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

@Suite struct SkillTests {
    @Test func readsTheFormsSkillsUse() {
        #expect(SkillLibrary.frontMatter("---\nname: pdf\ndescription: Read: PDFs\n---\nname: no") == ["name": "pdf", "description": "Read: PDFs"])
        #expect(SkillLibrary.frontMatter("---\ndescription: >-\n  One\n  two.\nname: x\n---")["description"] == "One two.")
        #expect(SkillLibrary.frontMatter("---\ndescription: \"Say \\\"hi\\\"\"\n---")["description"] == "Say \"hi\"")
        #expect(SkillLibrary.frontMatter("# No front matter").isEmpty)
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
