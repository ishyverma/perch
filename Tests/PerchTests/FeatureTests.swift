import Foundation
import Testing
@testable import Perch

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func session(_ pid: pid_t, _ agent: Agent, _ state: SessionState, spent: Double = 0) -> Session {
    var s = Session(pid: pid, agent: agent, sessionId: "\(pid)", project: "p\(pid)", state: state, startedAt: now)
    s.spent = spent
    return s
}
private func json(_ text: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:] }

@Suite struct TurnTests {
    private func log(_ lines: [String]) -> ClaudeLog {
        var log = ClaudeLog(url: URL(fileURLWithPath: "/nowhere"))
        for line in lines { log.read(Data(line.utf8)) }
        return log
    }
    private func call(_ id: String, _ name: String, _ input: String) -> String {
        #"{"type":"assistant","message":{"id":"m\#(id)","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
    }
    private func result(_ id: String, failed: Bool = false) -> String {
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(failed)}]}}"#
    }
    @Test func sumsUpWhatHappened() {
        let turn = log([
            call("1", "Edit", #"{"file_path":"/a.ts","old_string":"x\ny\nz","new_string":"x\nq\nr\nz"}"#), result("1"),
            call("2", "Write", #"{"file_path":"/b.ts","content":"1\n2"}"#), result("2", failed: true), // did not happen
            call("3", "Bash", #"{"command":"cd app && npm test"}"#), result("3"),
            #"{"type":"assistant","message":{"id":"z","content":[{"type":"text","text":"All done"}]}}"#,
        ]).turn
        #expect(turn.files == ["/a.ts"] && turn.added == 2 && turn.removed == 1)
        #expect(turn.tests == .passed && turn.message == "All done")
    }
    @Test func aNewPromptStartsOver() {
        let turn = log([call("1", "Bash", #"{"command":"npm test"}"#), result("1", failed: true),
                        #"{"type":"user","message":{"content":"next thing"}}"#]).turn
        #expect(turn == Turn())
    }
    @Test func noticesLoopsAndForgetsThemWhenTheyEnd() {
        let fail = (1...3).flatMap { [call("\($0)", "Bash", #"{"command":"make"}"#), result("\($0)", failed: true)] }
        #expect(log(fail).turn.isLooping)
        #expect(!log(Array(fail.prefix(4))).turn.isLooping)
        #expect(!log(fail + [call("9", "Bash", #"{"command":"make"}"#), result("9")]).turn.isLooping)
    }
    @Test func limitStopsAreKnown() {
        let stop = #"{"type":"assistant","isApiErrorMessage":true,"error":"rate_limit","message":{"content":[{"type":"text","text":"You've hit your limit"}]}}"#
        #expect(log([stop]).turn.hitLimit && log([stop]).turn.message == nil)
        #expect(!log([stop.replacingOccurrences(of: "rate_limit", with: "server_error")]).turn.hitLimit)
    }
    @Test func claimsNothingAboutTestsItCannotKnow() {
        for command in ["npm test", "pnpm run test:unit", "cargo test --all", "npx vitest run", "./test.sh", "swift test 2>&1", "go test ./..."] { #expect(Turn.isTest(command), "\(command)") }
        for command in ["npm test | tail -5", "npm test; true", "npm test || true", "cat test.txt", "test -f x", "npm run build", "npm test &"] { #expect(!Turn.isTest(command), "\(command)") }
    }
    @Test func oneReplyIsCountedOnce() {
        func entry(_ id: String, _ output: Int) -> String { #"{"type":"assistant","message":{"id":"\#(id)","usage":{"input_tokens":10,"output_tokens":\#(output)},"content":[]}}"# }
        #expect(log([entry("a", 1), entry("a", 1), entry("a", 4)]).spent == 30)
        #expect(log([entry("a", 1), entry("b", 1)]).spent == 30)
    }
    @Test func codexTurns() {
        var log = CodexLog(url: URL(fileURLWithPath: "/nowhere"))
        for line in [#"{"payload":{"type":"task_started"}}"#,
                     #"{"payload":{"type":"function_call","call_id":"1","name":"exec_command","arguments":"{\"cmd\":\"cargo test\"}"}}"#,
                     #"{"payload":{"type":"function_call_output","call_id":"1","output":"Wall time: 1 seconds\nProcess exited with code 101\nOutput:\nexit code: 0"}}"#,
                     #"{"payload":{"type":"patch_apply_end","success":true,"changes":{"/x.rs":{"type":"update","unified_diff":"@@ -1 +1,2 @@\n-a\n+b\n+c\n"}}}}"#,
                     #"{"payload":{"type":"task_complete","last_agent_message":"Fixed"}}"#] { log.read(Data(line.utf8), folder: nil) }
        #expect(log.turn.tests == .failed && log.turn.message == "Fixed")
        #expect(log.turn.files == ["/x.rs"] && log.turn.added == 2 && log.turn.removed == 1)
        let id = "0199a213-81c0-7800-8aa1-bbab2a035a53"
        #expect(CodexLog.sessionId(of: URL(fileURLWithPath: "/rollout-2026-12-12T10-00-00-\(id).jsonl")) == id)
        #expect(CodexLog.sessionId(of: URL(fileURLWithPath: "/rollout-1.jsonl")) == nil)
    }
}

/// `#expect` cannot call something that changes a struct.
private final class Box<T> { var value: T; init(_ value: T) { self.value = value } }
private extension Box where T == AlertFilter {
    func allows(_ session: Session, level: Prefs.Alerts, muted: Set<Agent>, now: Date = Date()) -> Bool { value.allows(session, level: level, muted: muted, now: now) }
}
private extension Box where T == StuckWatch {
    func news(in sessions: [Session], now: Date) -> [Session] { value.news(in: sessions, now: now) }
}

@Suite struct AlertTests {
    @Test func guessedFinishesAreSaidOnce() {
        let filter = Box(AlertFilter()); var guess = session(1, .antigravity, .idle)
        guess.isGuess = true
        #expect(filter.allows(guess, level: .all, muted: [], now: now))
        #expect(!filter.allows(guess, level: .all, muted: [], now: now.addingTimeInterval(90)))
        #expect(filter.allows(guess, level: .all, muted: [], now: now.addingTimeInterval(700)))
        // An agent that says it is done is believed every time.
        let sure = session(2, .claude, .idle)
        #expect(filter.allows(sure, level: .all, muted: [], now: now) && filter.allows(sure, level: .all, muted: [], now: now))
    }
    @Test func levelsAndMutes() {
        let filter = Box(AlertFilter())
        #expect(!filter.allows(session(1, .claude, .idle), level: .needsYou, muted: []))
        #expect(filter.allows(session(1, .claude, .needsYou), level: .needsYou, muted: []))
        #expect(!filter.allows(session(1, .claude, .needsYou), level: .off, muted: []))
        #expect(!filter.allows(session(1, .claude, .needsYou), level: .all, muted: [.claude]))
    }
    @Test func stuckIsAnnouncedOnce() {
        let watch = Box(StuckWatch()); var quiet = session(1, .claude, .working)
        quiet.lastEventAt = now.addingTimeInterval(-700)
        #expect(watch.news(in: [quiet], now: now).count == 1)
        #expect(watch.news(in: [quiet], now: now.addingTimeInterval(60)).isEmpty)
        #expect(StuckWatch.find(in: [quiet], now: now)[quiet.id] == "Quiet for 11 min")
        quiet.activity.step = "Running a subagent"
        #expect(StuckWatch.find(in: [quiet], now: now).isEmpty)
        quiet.activity.step = nil; quiet.state = .idle
        #expect(StuckWatch.find(in: [quiet], now: now).isEmpty)
    }
}

@Suite struct ShareTests {
    private func limit(_ used: Double, reset: Double = 9_000) -> Limit {
        Limit(agent: .claude, account: nil, window: 18_000, used: used, resetsAt: now.addingTimeInterval(reset), observedAt: now)
    }
    @Test func splitsEachRiseByWork() {
        var shares = LimitShares()
        shares.note([limit(0.1)], sessions: [session(1, .claude, .working, spent: 1_000), session(2, .claude, .working), session(3, .codex, .working)])
        let later = [session(1, .claude, .working, spent: 1_300), session(2, .claude, .working, spent: 100), session(3, .codex, .working, spent: 900)]
        shares.note([limit(0.5)], sessions: later)
        #expect(abs((shares.biggest(for: later[0], now: now)?.share ?? 0) - 0.3) < 0.001)
        #expect(abs((shares.biggest(for: later[1], now: now)?.share ?? 0) - 0.1) < 0.001)
        #expect(shares.biggest(for: later[2], now: now) == nil)
        shares.note([limit(0.02, reset: 27_000)], sessions: later) // a new window
        #expect(shares.biggest(for: later[0], now: now) == nil)
    }
    @Test func usedElsewhereIsNobodysFault() {
        var shares = LimitShares()
        let idle = [session(1, .claude, .idle, spent: 1_000)]
        shares.note([limit(0.1)], sessions: idle)
        shares.note([limit(0.5)], sessions: idle)
        #expect(shares.biggest(for: idle[0], now: now) == nil)
    }
}

@Suite struct UsageTests {
    @Test func countsWorkAndRemembersIt() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())/usage.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let noon = Calendar.current.startOfDay(for: now).addingTimeInterval(12 * 3600)
        var log = UsageLog(file: file)
        log.note([session(1, .claude, .working), session(2, .codex, .idle)], at: noon)
        log.note([session(1, .claude, .working), session(2, .codex, .idle)], at: noon.addingTimeInterval(300))
        log.note([session(1, .claude, .idle), session(2, .codex, .idle)], at: noon.addingTimeInterval(600))
        log.note([session(1, .claude, .working)], at: noon.addingTimeInterval(700))
        log.note([session(1, .claude, .working)], at: noon.addingTimeInterval(9_000)) // asleep in between
        log.save(at: noon)
        let day = UsageLog(file: file).total(days: 1, now: noon)
        #expect(day.agents == ["claude": 600] && day.projects == ["p1": 600] && day.finished == 1)
        #expect(UsageLog(file: file).mostUsed(now: noon) == .claude)
        #expect(UsageLog(file: nil).mostUsed() == nil)
    }
    @Test func wrapTimes() {
        #expect([300, 3_600, 5_400].map { Wrap.duration($0) } == ["5m", "1h", "1h 30m"])
    }
}

@Suite struct AntigravityTests {
    @Test func readsQuotas() {
        let limits = Limit.antigravity(json(#"{"quota":{"gemini-weekly":{"remaining_fraction":0.75,"reset_time":"2027-01-20T08:00:00Z"},"gemini-5h":{"remaining_fraction":0.5,"reset_in_seconds":600},"old":{"remaining_fraction":1,"reset_in_seconds":60,"disabled":true},"odd":{"remaining_amount":4,"reset_in_seconds":60}}}"#), observedAt: now)
        #expect(Set(limits.map(\.name)) == ["Antigravity Gemini week", "Antigravity Gemini 5h"])
        #expect(limits.first { $0.window > 86_400 }?.used == 0.25)
        #expect(Limit.antigravity([:], observedAt: now).isEmpty)
    }
    @Test func itsOwnWordBeatsAGuess() {
        var one = session(1, .antigravity, .idle)
        (one.folder, one.isGuess) = ("/w", true)
        func report(_ text: String) -> AntigravitySource.Report { AntigravitySource.report(json(text)) }
        let busy = report(#"{"agent_state":"tool_use","cwd":"/w"}"#)
        #expect(AntigravitySource.fill([one], from: [busy]).first?.state == .working)
        #expect(AntigravitySource.fill([one], from: [busy]).first?.isGuess == false)
        #expect(report(#"{"agent_state":"tool_use","tool_confirmation_pending":true}"#).state == .needsYou)
        #expect(AntigravitySource.fill([one], from: [busy, busy]).first?.state == .idle) // two chats in one folder
    }
    @Test func pausesBetweenStepsAreNotFinishes() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func write(_ path: String, ago: Double) throws {
            let file = home.appendingPathComponent(".gemini/antigravity-cli/\(path)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-ago)], ofItemAtPath: file.path)
        }
        let source = AppAgentSource(home: home) { _ in }
        try write("conversations/abc.pb", ago: 40); source.findRecentLogs()
        try write("brain/abc/task.md", ago: 1); source.findRecentLogs()
        #expect(source.sessions(now: Date().addingTimeInterval(45)).map(\.state) == [.working])
        #expect(source.sessions(now: Date().addingTimeInterval(45)).first?.isGuess == true)
    }
    @Test func keepsItsOwnStatusLine() throws {
        let text = try SettingsText.setCommand("x", in: "{}\n", extra: ["stack_with_default": true])
        #expect((json(text)["statusLine"] as? [String: Any])?["stack_with_default"] as? Bool == true)
        #expect(try SettingsText.removeStatusLine(from: text).filter { !$0.isWhitespace } == "{}")
    }
}

@Suite struct HookTests {
    private let group: [String: Any] = ["hooks": [["type": "command", "command": "'/a b/perch' --ask 's'", "timeout": 9]]]
    private let command = "'/a b/perch' --ask 's'"
    private func roundTrip(_ text: String) throws {
        let with = try SettingsText.addHook(group, on: "PermissionRequest", in: text)
        #expect(SettingsText.hasHook(command, on: "PermissionRequest", in: with))
        #expect(!SettingsText.hasHook(command, on: "PermissionRequest", in: text))
        #expect(try SettingsText.removeHook(command, on: "PermissionRequest", from: with) == text)
        // Claude Code writes the file again in its own style when a setting changes.
        let again = String(decoding: try JSONSerialization.data(withJSONObject: json(with), options: .prettyPrinted), as: UTF8.self)
        let without = try SettingsText.removeHook(command, on: "PermissionRequest", from: again)
        #expect(NSDictionary(dictionary: json(without)).isEqual(to: json(text)))
    }
    @Test func comesAndGoesWithoutATrace() throws {
        try roundTrip("{\n  \"model\": \"opus\"\n}\n")
        try roundTrip("{\n  \"hooks\": {\n    \"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"say ]}\"}]}]\n  },\n  \"a\": 1\n}\n")
        try roundTrip("{\n  \"hooks\": {\n    \"PermissionRequest\": [\n      {\"matcher\": \"Bash\", \"hooks\": []}\n    ]\n  }\n}\n")
    }
    /// For trying a real settings file: PERCH_SETTINGS=<a copy> ./test.sh
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PERCH_SETTINGS"] != nil)) func aRealFile() throws {
        try roundTrip(try String(contentsOfFile: ProcessInfo.processInfo.environment["PERCH_SETTINGS"]!, encoding: .utf8))
    }
    @Test func leavesAGroupSomeoneElseJoined() throws {
        let shared = #"{"hooks":{"PermissionRequest":[{"hooks":[{"command":"'/a b/perch' --ask 's'"},{"command":"theirs"}]}]}}"#
        #expect(throws: (any Error).self) { try SettingsText.removeHook(command, on: "PermissionRequest", from: shared) }
    }
}

@Suite struct ApprovalTests {
    private func request(_ tool: String, _ input: String) -> Data { Data(#"{"session_id":"s","cwd":"/w/app","tool_name":"\#(tool)","tool_input":\#(input)}"#.utf8) }

    @Test func showsEverythingThatMatters() throws {
        let bash = try #require(Approval(request("Bash", #"{"command":"rm -rf build","description":"Tidy up"}"#)))
        #expect(bash.detail == "rm -rf build" && bash.reason == "Tidy up" && bash.project == "app")
        #expect(Approval(request("Bash", #"{"command":"ls","dangerouslyDisableSandbox":true}"#))?.detail.contains("dangerouslyDisableSandbox") == true)
        #expect(Approval(request("Edit", #"{"file_path":"/x","old_string":"a","new_string":"b"}"#))?.detail == "/x\n- a\n+ b")
        #expect(Approval(request("mcp__db__drop", #"{"table":"users"}"#))?.detail.contains("users") == true)
    }
    @Test func hiddenCharactersAreShown() {
        #expect(Approval(request("Bash", #"{"command":"echo ‮hi​"}"#))?.detail == "echo \\u{202e}hi\\u{200b}")
    }
    @Test func answersQuestions() throws {
        let ask = try #require(Approval(request("AskUserQuestion", #"{"questions":[{"question":"Which?","options":[{"label":"A","description":"a"},{"label":"B"}],"multiSelect":true}]}"#)))
        #expect(ask.questions == [Question(text: "Which?", header: nil, options: [.init(label: "A", detail: "a"), .init(label: "B", detail: nil)], takesSeveral: true)])
        let decision = (json(ask.choosing(["Which?": "A, B"]).reply)["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
        let input = decision?["updatedInput"] as? [String: Any]
        #expect(decision?["behavior"] as? String == "allow" && input?["answers"] as? [String: String] == ["Which?": "A, B"])
        #expect((input?["questions"] as? [Any])?.count == 1)
    }
    @Test func plansCanBeSentBack() throws {
        let plan = try #require(Approval(request("ExitPlanMode", ##"{"plan":"# Do it\n- one"}"##)))
        #expect(plan.plan == "# Do it\n- one" && plan.summary == "Plan is ready")
        #expect(plan.agreeing.reply.contains(#""updatedInput":{"plan":"#) && plan.agreeing.reply.contains(#""behavior":"allow""#))
        #expect(Approval(request("Bash", #"{"command":"ls"}"#))?.agreeing == .allow)
        #expect(Approval.revising("say \"hi\"").reply.contains(#"say \"hi\""#))
        #expect(PlanText.lines("# A\n\n\n  - b\n```\n# c\n```\nd") == [.heading("A"), .gap, .item("b", depth: 1), .code("# c"), .text("d")])
    }
    @Test func leavesOddRequestsToTheTerminal() {
        #expect(Approval(request("AskUserQuestion", "{}")) == nil)
        #expect(Approval(request("AskUserQuestion", #"{"questions":[{"question":"Which?","options":[{"name":"A"}]}]}"#)) == nil)
        #expect(Approval(request("ExitPlanMode", "{}")) == nil)
        #expect(Approval(request("Bash", #"{"command":"\#(String(repeating: "x", count: 30_000))"}"#)) == nil)
        #expect(Approval(Data("nonsense".utf8)) == nil)
    }

    /// The real helper, the real socket, and each way a request can end.
    @Test func helperAndServer() async throws {
        let folder = URL(fileURLWithPath: "/tmp/perch-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("perch-status"), path = folder.appendingPathComponent("a.sock").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/PerchStatus/main.c").path
        _ = try await Self.run("/usr/bin/cc", ["-o", helper.path, source], input: Data())

        // Nobody listening: silent, and at once.
        #expect(try await Self.run(helper.path, ["--ask", path], input: request("Bash", #"{"command":"ls"}"#)) == "")

        let (asked, ask) = AsyncStream.makeStream(of: Approval.self), (gone, go) = AsyncStream.makeStream(of: UUID.self)
        let server = ApprovalServer(path: path, onAsk: { ask.yield($0) }, onGone: { go.yield($0) })
        server.start()
        while !FileManager.default.fileExists(atPath: path) { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        var questions = asked.makeAsyncIterator(), ended = gone.makeAsyncIterator()

        for answer in [Approval.Answer.allow, .deny, .terminal] {
            async let output = Self.run(helper.path, ["--ask", path], input: request("Bash", #"{"command":"ls"}"#))
            let approval = try #require(await questions.next())
            server.answer(approval.id, answer)
            #expect(try await output == answer.reply)
        }
        // Two at once, answered the other way round.
        async let first = Self.run(helper.path, ["--ask", path], input: request("Bash", #"{"command":"one"}"#))
        async let second = Self.run(helper.path, ["--ask", path], input: request("Bash", #"{"command":"two"}"#))
        for _ in 0..<2 {
            let approval = try #require(await questions.next())
            server.answer(approval.id, approval.detail == "one" ? .deny : .allow)
        }
        #expect(try await first == Approval.Answer.deny.reply)
        #expect(try await second == Approval.Answer.allow.reply)

        // Answered in the terminal: Claude stops the helper.
        let process = Process(), pipe = Pipe()
        (process.executableURL, process.arguments, process.standardInput) = (helper, ["--ask", path], pipe)
        try process.run()
        pipe.fileHandleForWriting.write(request("Bash", #"{"command":"ls"}"#))
        try pipe.fileHandleForWriting.close()
        let approval = try #require(await questions.next())
        process.terminate()
        #expect(await ended.next() == approval.id)

        // Perch quits: the helper lets Claude carry on.
        async let orphan = Self.run(helper.path, ["--ask", path], input: request("Bash", #"{"command":"ls"}"#))
        _ = await questions.next()
        server.stop()
        #expect(try await orphan == "")
    }

    private static func run(_ program: String, _ arguments: [String], input: Data) async throws -> String {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async {
                let process = Process(), stdin = Pipe(), stdout = Pipe()
                process.executableURL = URL(fileURLWithPath: program)
                (process.arguments, process.standardInput, process.standardOutput) = (arguments, stdin, stdout)
                do { try process.run() } catch { return done.resume(throwing: error) }
                stdin.fileHandleForWriting.write(input)
                try? stdin.fileHandleForWriting.close()
                let data = stdout.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                done.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }
}

@Suite struct StartTests {
    private func limit(_ agent: Agent, _ account: String?, used: Double, window: Double = 18_000, age: Double = 0) -> Limit {
        Limit(agent: agent, account: account, window: window, used: used, resetsAt: now.addingTimeInterval(9_000), observedAt: now.addingTimeInterval(-age))
    }
    @Test func picksTheAccountWithMostRoom() {
        let limits = [limit(.claude, nil, used: 0.1), limit(.claude, nil, used: 0.9, window: 604_800), limit(.claude, "work", used: 0.4), limit(.codex, nil, used: 0.5)]
        #expect(BestAccount.find(in: limits, now: now) == BestAccount(agent: .claude, account: "work", left: 60))
        #expect(BestAccount.find(in: [limit(.claude, nil, used: 0.1, age: 30_000)], now: now) == nil) // too old to trust
        #expect(BestAccount.find(in: [limit(.claude, nil, used: 1)], now: now) == nil)
    }
    @Test func scriptsSurviveOddNames() throws {
        let script = Launcher.script(.claude, account: "work", in: "/a/it's $(x)", resuming: "id", home: "/h")
        #expect(script.contains(#"cd -- '/a/it'\''s $(x)'"#))
        #expect(script.contains(#"'CLAUDE_CONFIG_DIR='\''/h/.claude-work'\'' claude --resume '\''id'\'''"#))
        #expect(Launcher.script(.codex, account: nil, in: "/a", resuming: "id", home: "/h").contains(#"codex resume"#))
    }
    @Test func mainAgentComesFirst() {
        let limits = [limit(.codex, nil, used: 1), limit(.claude, nil, used: 0.1), limit(.claude, "b", used: 0.2)]
        #expect(RaceLane.race(limits, first: .claude, count: 3, now: now).map(\.limit.agent) == [.claude, .claude, .codex])
        #expect(RaceLane.race(limits, first: .codex, count: 1, now: now).map(\.limit.agent) == [.codex])
    }
}

@Suite struct CodexLimitTests {
    @Test func readsWhatCodexAnswers() {
        let reply = json(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":41,"windowDurationMins":300,"resetsAt":1800003600},"secondary":{"usedPercent":5,"windowDurationMins":10080,"resetsAt":1800300000}}}}"#)
        guard case .limits(let limits) = CodexLimits.read(reply, now: now) else { Issue.record("no limits"); return }
        #expect(limits.map(\.name) == ["Codex 5h", "Codex week"] && limits.map(\.used) == [0.41, 0.05] && limits[0].observedAt == now)
        #expect(CodexLimits.read(json(#"{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}"#)) == .unlimited)
        #expect(CodexLimits.read(json(#"{"id":2,"error":{"message":"chatgpt authentication required"}}"#)) == .failed)
    }
    @Test func aBrokenCodexIsNotWaitedFor() { #expect(CodexLimits.ask("/usr/bin/false") == .failed) }
}

@Suite struct AskedLimitTests {
    @Test func readsWhatClaudeAnswers() {
        let reply = json(#"{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":9,"resets_at":"2026-12-30T20:10:00+00:00"},"seven_day":{"utilization":81,"resets_at":"2027-01-02T05:00:00.250000+00:00"},"seven_day_opus":null}}"#)
        guard case .limits(let limits) = ClaudeLimits.read(reply, account: "work", now: now) else { Issue.record("no limits"); return }
        #expect(limits.map(\.name) == ["Claude work 5h", "Claude work week"] && limits.map(\.used) == [0.09, 0.81])
        #expect(limits[0].resetsAt == Date(timeIntervalSince1970: 1_798_661_400))
        #expect(ClaudeLimits.read(json(#"{"rate_limits_available":false,"rate_limits":null}"#), account: nil) == .unlimited)
        #expect(ClaudeLimits.read(json(#"{"rate_limits_available":true,"rate_limits":null}"#), account: nil) == .failed)
        #expect(ClaudeLimits.read([:], account: nil) == .failed)
    }
    @Test func readsWhatAntigravityAnswers() {
        let bucket = #"{"remaining_fraction":0.75,"reset_time":"2027-01-20T08:00:00Z"}"#
        let reply = json(#"{"command":{"data":{"groups":[{"buckets":[{"id":"gemini-weekly","remaining_fraction":0.75,"reset_time":"2027-01-20T08:00:00Z"}]}]}}}"#)
        // The same limit, whether it was asked or its status line said so.
        #expect(AntigravityLimits.read(reply, now: now) == .limits(Limit.antigravity(json(#"{"quota":{"gemini-weekly":\#(bucket)}}"#), observedAt: now)))
        #expect(AntigravityLimits.read(json(#"{"status":"ERROR"}"#)) == .failed)
    }
    @Test func aCommandThatHangsIsLeft() {
        let start = Date()
        let answer: Int? = AgentCommand.talk(to: "/bin/sleep", ["20"], timeout: 0.5) { _, _ in 1 }
        #expect(answer == nil && Date().timeIntervalSince(start) < 5)
    }
    @Test func aHelperLeftRunningIsNotWaitedFor() {
        let start = Date()
        let answer = AgentCommand.talk(to: "/bin/sh", ["-c", #"sleep 20 & printf '{"a":7}\n'"#]) { json, _ in json["a"] as? Int }
        #expect(answer == 7 && Date().timeIntervalSince(start) < 5)
    }
    @Test func theLastLineNeedsNoEnd() {
        #expect(AgentCommand.talk(to: "/bin/sh", ["-c", #"printf 'hello\n{"a":7}'"#]) { json, _ in json["a"] as? Int } == 7)
    }
}

@Suite struct LimitBookTests {
    private func limit(_ agent: Agent, _ used: Double, at seen: Double, reset: Double = 9_000, window: Double = 18_000, account: String? = nil) -> Limit {
        Limit(agent: agent, account: account, window: window, used: used, resetsAt: now.addingTimeInterval(reset), observedAt: now.addingTimeInterval(seen))
    }
    @Test func anEmptyReportClearsNothing() {
        var book = LimitBook()
        book.note([limit(.antigravity, 0.3, at: 0)], isWhole: true)
        // What the status line says before the first message.
        book.note([], isWhole: false)
        #expect(book.all.map(\.used) == [0.3])
    }
    @Test func onlyAnAnswerCanLowerAFigure() {
        var book = LimitBook()
        book.note([limit(.claude, 0.5, at: 0)], isWhole: true)
        book.note([limit(.claude, 0.2, at: 10)], isWhole: false) // an idle chat repeating itself
        #expect(book.all[0].used == 0.5)
        book.note([limit(.claude, 0.4, at: 20)], isWhole: true)
        #expect(book.all[0].used == 0.4)
        book.note([limit(.claude, 0.9, at: 5)], isWhole: true) // late
        #expect(book.all[0].used == 0.4)
        book.note([limit(.claude, 0.01, at: 30, reset: 27_000)], isWhole: false) // a new window
        #expect(book.all[0].used == 0.01)
        book.note([limit(.claude, 0.99, at: 40)], isWhole: false) // the one before it, again
        #expect(book.all[0].used == 0.01)
    }
    @Test func anAnswerDropsWhatIsGone() {
        var book = LimitBook()
        book.note([limit(.codex, 0.5, at: 0), limit(.codex, 0.5, at: 0, reset: 5, window: 604_800), limit(.claude, 0.5, at: 0), limit(.claude, 0.1, at: 0, account: "work")], isWhole: true)
        book.note([limit(.codex, 0.1, at: 10, window: 2_592_000)], isWhole: true)
        // The 5h limit is gone. The weekly one has reset, so it is full.
        #expect(Set(book.all.filter { $0.agent == .codex }.map(\.window)) == [2_592_000, 604_800])
        #expect(book.all.filter { $0.agent == .claude }.count == 2)
        book.forget(.claude)
        #expect(book.all.allSatisfy { $0.agent == .codex })
    }
    @Test func lastFiguresAreThereAtLaunch() {
        let store = LimitStore(file: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())/limits.json"))
        defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
        #expect(store.load().isEmpty)
        let all = [limit(.antigravity, 0.3, at: 0), limit(.claude, 0.1, at: 0, account: "work")]
        store.save(all); store.finish()
        #expect(store.load() == all)
    }
    @Test func everyAgentKeepsALane() {
        let all = [limit(.claude, 0.9, at: 0), limit(.claude, 0.8, at: 0, window: 604_800), limit(.claude, 0.7, at: 0, account: "a"), limit(.claude, 0.6, at: 0, account: "b"),
                   limit(.codex, 0.5, at: 0), limit(.codex, 0.4, at: 0, window: 604_800), limit(.antigravity, 0, at: 0)]
        let lanes = RaceLane.race(all, first: .claude, count: 5, now: now)
        #expect(lanes.count == 5 && Set(lanes.map(\.limit.agent)) == [.claude, .codex, .antigravity] && lanes[0].limit.agent == .claude)
        #expect(RaceLane.race(Array(all.prefix(2)), first: .codex, count: 5, now: now).count == 2)
    }
}

@MainActor @Suite struct LimitPromptTests {
    @Test func saysWhatItIsWaitingFor() {
        let model = NotchModel()
        (model.isClaudeConnected, model.isAntigravityConnected) = (true, true)
        model.lanes = [RaceLane(Limit(agent: .claude, account: nil, window: 18_000, used: 0.1, resetsAt: Date().addingTimeInterval(60), observedAt: Date()))]
        // Turned on, but not the main agent: it still says so at once.
        #expect(model.prompt == .asking(.antigravity))
        model.answers[.antigravity] = .failed
        #expect(model.prompt == .failed(.antigravity))
        model.isAntigravityConnected = false
        #expect(model.prompt == nil)
        model.lanes = []
        #expect(model.prompt == .asking(.claude))
        model.answers[.claude] = .unlimited
        #expect(model.prompt == .noLimits(.claude))
    }
    @Test func asksOnceAndNotTooOften() async throws {
        var heard = 0
        let asker = LimitAsker(ask: { .unlimited }) { _ in heard += 1 }
        asker.refresh(); asker.refresh()
        try await Task.sleep(for: .milliseconds(300))
        asker.refresh(olderThan: 60)
        try await Task.sleep(for: .milliseconds(300))
        #expect(heard == 1 && !asker.isAsking)
        asker.refresh()
        try await Task.sleep(for: .milliseconds(300))
        #expect(heard == 2)
    }
    /// Agents report many times a minute. The same news again must not redraw the panel.
    @Test func theSameNewsDrawsNothing() {
        let controller = NotchController(account: Account(site: nil, key: nil), defaults: UserDefaults(suiteName: "perch.test")!)
        controller.messenger.canType = { _ in true }
        let sessions = [session(1, .claude, .working), session(2, .codex, .idle)]
        let limits = [Limit(agent: .claude, account: nil, window: 18_000, used: 0.1, resetsAt: Date().addingTimeInterval(6_000), observedAt: Date())]
        controller.update(sessions); controller.update(limits: limits)
        var changes = 0
        let watch = controller.model.objectWillChange.sink { changes += 1 }
        controller.update(sessions); controller.update(limits: limits)
        #expect(changes == 0)
        watch.cancel()
    }
}

@Suite(.serialized) struct QuietTests {
    @Test func nightsCrossMidnight() {
        let store = Prefs.store, name = "perch.quiet.\(UUID())"
        Prefs.store = UserDefaults(suiteName: name)!
        defer { Prefs.store.removePersistentDomain(forName: name); Prefs.store = store }
        func at(_ hour: Int) -> Date { Calendar.current.startOfDay(for: now).addingTimeInterval(Double(hour) * 3600 + 60) }
        #expect(!Prefs.isQuiet(at: at(23)))
        Prefs.quietHours = (22, 8)
        #expect([23, 0, 7].allSatisfy { Prefs.isQuiet(at: at($0)) } && [8, 12, 21].allSatisfy { !Prefs.isQuiet(at: at($0)) })
        Prefs.quietHours = (0, 9)
        #expect(Prefs.isQuiet(at: at(0)) && !Prefs.isQuiet(at: at(23)))
        Prefs.quietHours = nil
        Prefs.quietUntil = at(13)
        #expect(Prefs.isQuiet(at: at(12)) && !Prefs.isQuiet(at: at(14)))
        #expect(Prefs.pet == .bird)
        Prefs.store.set(true, forKey: "birdOff")
        #expect(Prefs.pet == .nobody)
    }
}

@MainActor @Suite struct MessageTests {
    private final class Sent { var all: [String] = []; var works = true }
    private func setUp(_ sessions: [Session]) -> (NotchModel, Messenger, Sent) {
        let model = NotchModel(), messenger = Messenger(model: model), sent = Sent()
        messenger.canType = { $0.agent != .cursor }
        messenger.type = { text, session, _ in sent.all.append("\(session.project): \(text)"); return sent.works ? .sent : .failed }
        model.sessions = sessions
        messenger.update(sessions, previous: [:])
        return (model, messenger, sent)
    }
    @Test func choosesSomeoneItCanReach() {
        let (model, _, _) = setUp([session(1, .cursor, .working), session(2, .codex, .idle), session(3, .claude, .idle)])
        #expect(model.aim == .session(model.sessions[1].id) && model.ready.count == 2)
        model.target = .session("gone")
        #expect(model.aim == .session(model.sessions[1].id))
        model.sessions = []
        #expect(model.aim == nil)
        (model.folders, model.mainAgent) = (["/w"], .codex)
        #expect(model.aim == .new(.codex, folder: "/w"))
    }
    @Test func busyAgentsGetItWhenDone() async throws {
        let (model, messenger, sent) = setUp([session(1, .claude, .working)])
        func become(_ state: SessionState) {
            let before = [model.sessions[0].id: model.sessions[0].state]
            model.sessions = [session(1, .claude, state)]
            messenger.update(model.sessions, previous: before)
        }
        for text in ["one", "two"] { model.draft = text; messenger.sendDraft() }
        #expect(model.queued.values.first == ["one", "two"] && model.draft.isEmpty && sent.all.isEmpty)
        become(.idle); try await Task.sleep(for: .seconds(1.4))
        #expect(sent.all == ["p1: one"] && model.queued.values.first == ["two"])
        // Still idle: the second waits for the first to be done.
        become(.idle); try await Task.sleep(for: .seconds(1.3))
        #expect(sent.all.count == 1)
        become(.working); sent.works = false; become(.idle); try await Task.sleep(for: .seconds(1.4))
        #expect(model.queued.values.first == ["two"]) // could not be typed, so it is not lost
        model.sessions = []; messenger.update([], previous: [:])
        #expect(model.queued.isEmpty)
    }
    @Test func everyoneReadyGetsIt() async throws {
        let (model, messenger, sent) = setUp([session(1, .claude, .working), session(2, .codex, .idle), session(3, .claude, .idle)])
        (model.target, model.draft) = (.ready, " go ")
        messenger.sendDraft(); try await Task.sleep(for: .milliseconds(200))
        #expect(sent.all == ["p2: go", "p3: go"] && model.composerNote == "Sent to 2")
    }
    @Test func rowsUnderThePointer() {
        let (model, _, _) = setUp([session(1, .claude, .idle), session(2, .codex, .idle)])
        let top = model.notch.height + NotchModel.headerHeight
        #expect(model.row(at: top + 1)?.pid == 1 && model.row(at: top + 50)?.pid == 2 && model.row(at: top - 1) == nil && model.row(at: top + 100) == nil)
    }
}

@Suite struct LooksTests {
    @Test func everyCompanionIsDrawnWhole() {
        for pet in [Pet.cat, .frog, .ghost, .robot] {
            for mood in [BirdView.Mood.working, .asleep, .panicking] {
                for picture in PetArt.loop(pet, mood).pictures {
                    let rows = picture.split(separator: "\n")
                    #expect(rows.count == Bird.height && rows.allSatisfy { $0.count == Bird.width }, "\(pet) \(mood)")
                    #expect(Set(picture).subtracting([".", "\n"]).isSubset(of: PetArt.palette(pet).keys), "\(pet) \(mood)")
                }
            }
        }
    }
    @Test func everySoundIsHeardAndNoneIsTooLoud() {
        for style in Sounds.Style.allCases {
            let data = Sounds.wave([(440, 0)], style: style)
            let peak = data.dropFirst(44).withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
            #expect((3_000...20_000).contains(peak), "\(style) \(peak)")
        }
    }
    @Test func newAgentsGetTheirFirstMessage() {
        #expect(Launcher.script(.claude, account: nil, in: "/a", resuming: nil, saying: "it's on", home: "/h").contains("claude -- "))
    }
}

@Suite struct ClosedAgentTests {
    private func codex(_ source: String, done: Bool, alive: Bool) throws -> [Session] {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".codex/sessions/2026/12/15/rollout-1.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"""
        {"type":"session_meta","payload":{"cwd":"/w/app","originator":"x","source":\#(source)}}
        {"type":"event_msg","payload":{"type":"\#(done ? "task_complete" : "task_started")"}}

        """#.utf8).write(to: file)
        let app = AppAgentSource(home: home) { _ in }
        app.isCodexAlive = { alive }
        app.findRecentLogs()
        return app.sessions()
    }
    @Test func closedCodexSessionsAreNotListed() throws {
        // A terminal one is found by its process, never by the log it leaves behind.
        #expect(try codex(#""cli""#, done: true, alive: true).isEmpty && codex(#""cli""#, done: false, alive: true).isEmpty)
        #expect(try codex(#""vscode""#, done: true, alive: true).map(\.state) == [.idle])
        #expect(try codex(#""vscode""#, done: true, alive: false).isEmpty)
        #expect(try codex(#""exec""#, done: false, alive: true).map(\.state) == [.working])
        #expect(try codex(#""exec""#, done: true, alive: true).isEmpty)
        #expect(try codex(#"{"subagent":{"x":1}}"#, done: false, alive: true).isEmpty)
    }
}
