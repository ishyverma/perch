import Foundation

/// What a Claude Code transcript says, kept up to date line by line.
struct ClaudeLog {
    private var reader: LogReader
    private(set) var activity = Activity()
    private(set) var edits = Edits()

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
    /// Where the session runs, from the log's first line.
    private(set) var folder: String?
    var url: URL { reader.url }

    init(url: URL) {
        reader = LogReader(url: url)
        folder = Self.folder(in: url)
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
