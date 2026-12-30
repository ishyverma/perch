import Foundation

/// What a Claude Code transcript says, kept up to date line by line.
struct ClaudeLog {
    private var reader: LogReader
    private(set) var activity = Activity()
    private(set) var edits = Edits()
    private(set) var turn = Turn()
    /// Work done so far, weighted the way models are priced. Only its growth means anything.
    private(set) var spent = 0.0
    private(set) var lastEventAt: Date?
    private enum Call { case command(String), edit(String, (added: Int, removed: Int)) }
    private var calls: [String: Call] = [:]
    /// One reply is logged in several entries, each repeating its usage.
    private var counted: (id: String, cost: Double)?

    init(url: URL) { reader = LogReader(url: url) }

    mutating func update() {
        // One entry can be larger than the first read, such as a pasted file or a summary.
        repeat { for line in reader.newLines() { read(line) } } while activity.step == nil && reader.lookFurtherBack()
        edits.prune()
    }

    mutating func read(_ line: Data) {
        guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = entry["type"] as? String, type == "assistant" || type == "user",
              let message = entry["message"] as? [String: Any] else { return }

        let blocks = message["content"] as? [[String: Any]] ?? []
        if let date = LogTime.parse(entry["timestamp"]) { lastEventAt = date }
        if type == "assistant", let usage = message["usage"] as? [String: Any] { count(usage, of: message["id"] as? String) }
        if type == "assistant", let date = LogTime.parse(entry["timestamp"]) {
            for block in blocks where block["type"] as? String == "tool_use" {
                guard ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(block["name"] as? String ?? ""),
                      let input = block["input"] as? [String: Any],
                      let path = (input["file_path"] ?? input["notebook_path"]) as? String else { continue }
                edits.add(path, at: date, folder: entry["cwd"] as? String)
            }
        }

        // A subagent's edits count, but the row shows what the main agent is doing.
        guard entry["isSidechain"] as? Bool != true else { return }
        if type == "user" { heard(blocks, in: entry) } else { said(blocks, in: entry) }
        (activity.step, activity.kind) = type == "user" ? ("Thinking", .thinking) : Self.step(from: blocks)
        if type == "assistant", let usage = message["usage"] as? [String: Any] {
            let keys = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
            let total = keys.reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
            if total > 0 {
                activity.contextTokens = total
                activity.model = message["model"] as? String
            }
        }
    }

    private mutating func count(_ usage: [String: Any], of id: String?) {
        func tokens(_ key: String) -> Double { Double(usage[key] as? Int ?? 0) }
        let cost = tokens("input_tokens") + 1.25 * tokens("cache_creation_input_tokens")
            + 0.1 * tokens("cache_read_input_tokens") + 5 * tokens("output_tokens")
        if let id, let counted, counted.id == id {
            spent += max(0, cost - counted.cost)
            self.counted = (id, max(cost, counted.cost))
        } else {
            spent += cost
            counted = id.map { ($0, cost) }
        }
    }

    /// Either results of what it ran, or something the person said, which starts a new turn.
    private mutating func heard(_ blocks: [[String: Any]], in entry: [String: Any]) {
        let results = blocks.filter { $0["type"] as? String == "tool_result" }
        if results.isEmpty {
            if entry["isMeta"] as? Bool != true { (turn, calls) = (Turn(), [:]) }
            return
        }
        for result in results {
            guard let id = result["tool_use_id"] as? String, let call = calls.removeValue(forKey: id) else { continue }
            let worked = result["is_error"] as? Bool != true
            switch call {
            case .command(let command): turn.ran(command, worked: worked)
            case .edit(let path, let change): if worked { turn.edited(path, change) }
            }
        }
    }

    private mutating func said(_ blocks: [[String: Any]], in entry: [String: Any]) {
        if entry["isApiErrorMessage"] as? Bool == true {
            turn.hitLimit = entry["error"] as? String == "rate_limit"
            return
        }
        turn.hitLimit = false
        for block in blocks {
            if block["type"] as? String == "text", let text = block["text"] as? String, !text.isEmpty { turn.message = text }
            guard block["type"] as? String == "tool_use", let id = block["id"] as? String,
                  let input = block["input"] as? [String: Any] else { continue }
            func text(_ key: String) -> String { input[key] as? String ?? "" }
            switch block["name"] as? String {
            // In the background it reports success at once, whatever happens later.
            case "Bash": if input["run_in_background"] as? Bool != true { calls[id] = .command(text("command")) }
            case "Edit": calls[id] = .edit(text("file_path"), Turn.change(from: text("old_string"), to: text("new_string")))
            case "Write": calls[id] = .edit(text("file_path"), Turn.change(from: "", to: text("content")))
            case "NotebookEdit": calls[id] = .edit(text("notebook_path"), (0, 0))
            case "MultiEdit":
                let changes = (input["edits"] as? [[String: Any]] ?? []).map {
                    Turn.change(from: $0["old_string"] as? String ?? "", to: $0["new_string"] as? String ?? "")
                }
                calls[id] = .edit(text("file_path"), changes.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) })
            default: break
            }
        }
    }

    private static func step(from blocks: [[String: Any]]) -> (String, Activity.Kind) {
        guard let block = blocks.last else { return ("Working", .thinking) }
        switch block["type"] as? String {
        case "text": return ("Writing a reply", .writing)
        case "tool_use": break
        default: return ("Thinking", .thinking)
        }
        let input = block["input"] as? [String: Any] ?? [:]
        let file = (input["file_path"] as? String).map { ($0 as NSString).lastPathComponent } ?? "a file"
        switch block["name"] as? String ?? "" {
        case "Bash": return (input["description"] as? String ?? "Running a command", .running)
        case "Edit", "Write", "MultiEdit", "NotebookEdit": return ("Editing \(file)", .writing)
        case "Read": return ("Reading \(file)", .searching)
        case "WebSearch", "WebFetch": return ("Searching the web", .searching)
        case "Agent", "Task": return ("Running a subagent", .running)
        case let name: return ("Using \(name.components(separatedBy: "__").last ?? name)", .running)
        }
    }
}

/// What a Codex session log ("rollout") says.
struct CodexLog {
    private var reader: LogReader
    private(set) var state: SessionState?
    private(set) var activity = Activity()
    private(set) var edits = Edits()
    private(set) var limits: [Limit] = []
    private(set) var turn = Turn()
    private(set) var spent = 0.0
    private(set) var lastEventAt: Date?
    private var commands: [String: String] = [:]
    /// Where the session runs, from the log's first line.
    private(set) var folder: String?
    let origin: Origin
    var url: URL { reader.url }

    init(url: URL) {
        reader = LogReader(url: url)
        folder = Self.folder(in: url)
        origin = Self.origin(in: url)
    }

    /// Where a session was started, which decides how to tell that it has ended.
    enum Origin { case terminal, script, subagent, app }

    static func origin(in rollout: URL) -> Origin {
        guard let file = try? FileHandle(forReadingFrom: rollout) else { return .app }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 4096) else { return .app }
        return origin(String(decoding: data, as: UTF8.self))
    }
    static func origin(_ head: String) -> Origin {
        func has(_ value: String) -> Bool { head.range(of: "\"source\"\\s*:\\s*\(value)", options: .regularExpression) != nil }
        return has("\"cli\"") ? .terminal : has("\"exec\"") ? .script : has("\\{\\s*\"subagent\"") ? .subagent : .app
    }

    mutating func update(folder: String?) {
        let folder = folder ?? self.folder
        for line in reader.newLines() { read(line, folder: folder) }
        edits.prune()
    }

    mutating func read(_ line: Data, folder: String?) {
        guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = entry["payload"] as? [String: Any] else { return }
        let date = LogTime.parse(entry["timestamp"])
        if let date { lastEventAt = date }
        track(payload)
        switch payload["type"] as? String ?? entry["type"] as? String {
        case "task_complete", "turn_aborted": state = .idle
        case "task_started": state = .working
        case "function_call", "custom_tool_call", "local_shell_call":
            let edits = payload["name"] as? String == "apply_patch"
            (activity.step, activity.kind) = edits ? ("Editing files", .writing) : ("Running a command", .running)
        case "function_call_output", "custom_tool_call_output", "reasoning", "agent_reasoning":
            (activity.step, activity.kind) = ("Thinking", .thinking)
        case "agent_message": (activity.step, activity.kind) = ("Writing a reply", .writing)
        case "patch_apply_end":
            guard payload["success"] as? Bool == true, let date,
                  let changes = payload["changes"] as? [String: Any] else { return }
            for path in changes.keys { edits.add(path, at: date, folder: folder) }
        case "turn_context": activity.model = payload["model"] as? String ?? activity.model
        case "token_count":
            if let info = payload["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any] {
                func tokens(_ key: String) -> Double { Double(total[key] as? Int ?? 0) }
                spent = tokens("input_tokens") - 0.9 * tokens("cached_input_tokens") + 5 * tokens("output_tokens")
            }
            if let info = payload["info"] as? [String: Any], let last = info["last_token_usage"] as? [String: Any] {
                activity.contextTokens = last["input_tokens"] as? Int
            }
            if let date, let raw = payload["rate_limits"] as? [String: Any] {
                let found = Limit.codex(raw, observedAt: date)
                if !found.isEmpty { limits = found }
            }
        default: break
        }
    }

    /// Keeps up with the turn: what was said, changed and run.
    private mutating func track(_ payload: [String: Any]) {
        switch payload["type"] as? String {
        case "task_started": (turn, commands) = (Turn(), [:])
        case "agent_message": turn.message = payload["message"] as? String ?? turn.message
        case "task_complete": turn.message = payload["last_agent_message"] as? String ?? turn.message
        case "function_call":
            guard let id = payload["call_id"] as? String, let text = payload["arguments"] as? String,
                  let input = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
            // Some versions send one string, others a list such as ["bash", "-lc", "npm test"].
            let command = input["cmd"] as? String ?? input["command"] as? String ?? (input["command"] as? [String])?.last
            commands[id] = command
        case "function_call_output":
            guard let id = payload["call_id"] as? String, let command = commands.removeValue(forKey: id),
                  let output = payload["output"] as? String, let code = Self.exitCode(in: output) else { return }
            turn.ran(command, worked: code == 0)
        case "patch_apply_end":
            guard payload["success"] as? Bool == true, let changes = payload["changes"] as? [String: [String: Any]] else { return }
            for (path, change) in changes {
                let lines = (change["unified_diff"] as? String).map(Turn.change(inDiff:))
                turn.edited(path, lines ?? Turn.change(from: "", to: change["content"] as? String ?? ""))
            }
        default: break
        }
    }

    /// "rollout-2026-12-12T10-00-00-<id>.jsonl"
    static func sessionId(of rollout: URL) -> String? {
        let id = String(rollout.deletingPathExtension().lastPathComponent.suffix(36))
        return UUID(uuidString: id) == nil ? nil : id
    }

    /// Only the first lines are Codex's own. After them comes whatever the command printed.
    static func exitCode(in output: String) -> Int? {
        let head = output.prefix(300).components(separatedBy: "Output:")[0]
        guard let range = head.range(of: #"(?i)(exited with code|exit code:?|"exit_code":)\s*\d+"#, options: .regularExpression) else { return nil }
        return Int(head[range].split { !$0.isNumber }.last ?? "")
    }

    /// The first line can be very long, so search its start instead of parsing it.
    static func folder(in rollout: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: rollout) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 4096) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: #""cwd":"(\\.|[^"\\])*""#, options: .regularExpression) else { return nil }
        let object = try? JSONSerialization.jsonObject(with: Data("{\(text[range])}".utf8)) as? [String: String]
        return object?["cwd"]
    }
}
