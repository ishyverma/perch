import Foundation

/// Connects Perch to an agent's status line and permission requests, and undoes it.
///
/// Claude Code and Antigravity's command read the same `statusLine` setting. Only the text
/// of its `command` changes. The rest of settings.json keeps its exact bytes, and the
/// user's own command still runs.
struct ClaudeConnection {
    enum Failure: LocalizedError {
        case unreadable, unsafeEdit, notConnected, helperMissing
        var errorDescription: String? {
            switch self {
            case .unreadable: "The settings file could not be read. Nothing was changed."
            case .unsafeEdit: "Perch could not make this change safely. Nothing was changed."
            case .notConnected: "This is not connected to Perch."
            case .helperMissing: "Part of Perch is missing. Build or install it again."
            }
        }
    }

    let configDir: URL
    var agent = Agent.claude
    var support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Perch")

    private var settings: URL { configDir.appendingPathComponent("settings.json").resolvingSymlinksInPath() }
    private var helper: URL { support.appendingPathComponent("bin/perch-status") }
    var folder: URL { support.appendingPathComponent("\(agent.rawValue)/\(configDir.lastPathComponent)") }
    var statusFile: URL { folder.appendingPathComponent("status.json") }
    private var savedCommand: URL { folder.appendingPathComponent("command") }
    var backup: URL { folder.appendingPathComponent("settings-backup.json") }

    private var command: String { "\(quoted(helper.path)) \(quoted(folder.path))" }
    private func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    var isConnected: Bool { (try? current())?.command == command }

    private func current() throws -> (text: String, command: String?) {
        guard FileManager.default.fileExists(atPath: settings.path) else { return ("{}\n", nil) }
        guard let data = try? Data(contentsOf: settings), let text = String(data: data, encoding: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
        return (text, (json["statusLine"] as? [String: Any])?["command"] as? String)
    }

    func connect(helperSource: URL) throws {
        let (text, original) = try current()
        guard original != command else { return }
        // Antigravity can show its own line too. Claude has none of its own to lose.
        let edited = try SettingsText.setCommand(command, in: text, extra: agent == .antigravity ? ["stack_with_default": true] : [:])
        try installHelper(from: helperSource)
        try write(text, to: backup)
        try write(original ?? "", to: savedCommand)
        try replaceSettings(with: edited)
    }

    // MARK: Permission requests

    private var askCommand: String { "\(quoted(helper.path)) --ask \(quoted(support.appendingPathComponent("ask.sock").path))" }
    private var askGroup: [String: Any] { ["hooks": [["type": "command", "command": askCommand, "timeout": Int(Approval.patience) + 10]]] }

    var asksPerch: Bool { (try? current()).map { SettingsText.hasHook(askCommand, on: "PermissionRequest", in: $0.text) } ?? false }

    func connectApprovals(helperSource: URL) throws {
        let (text, _) = try current()
        // The helper from an older Perch does not know how to ask.
        try installHelper(from: helperSource)
        guard !asksPerch else { return }
        let edited = try SettingsText.addHook(askGroup, on: "PermissionRequest", in: text)
        try write(text, to: folder.appendingPathComponent("settings-backup-approvals.json"))
        try replaceSettings(with: edited)
    }

    func disconnectApprovals() throws {
        guard asksPerch else { throw Failure.notConnected }
        try replaceSettings(with: SettingsText.removeHook(askCommand, on: "PermissionRequest", from: current().text))
    }

    private func installHelper(from helperSource: URL) throws {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: helperSource.path) else { throw Failure.helperMissing }
        let privately: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: privately)
        try files.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: privately)
        // Outside the app, so moving or deleting Perch does not break the status line.
        let fresh = helper.appendingPathExtension("new")
        try? files.removeItem(at: fresh)
        try files.copyItem(at: helperSource, to: fresh)
        _ = try files.replaceItemAt(helper, withItemAt: fresh)
    }

    func disconnect() throws {
        let (text, now) = try current()
        guard now == command else { throw Failure.notConnected }
        let original = (try? String(contentsOf: savedCommand, encoding: .utf8)) ?? ""
        try replaceSettings(with: original.isEmpty ? SettingsText.removeStatusLine(from: text)
                                                   : SettingsText.setCommand(original, in: text))
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func replaceSettings(with text: String) throws {
        let files = FileManager.default
        let mode = (try? files.attributesOfItem(atPath: settings.path)[.posixPermissions]) ?? 0o600
        try Data(text.utf8).write(to: settings, options: .atomic)
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: settings.path)
    }
}

/// Edits one value in JSON text and leaves every other character alone.
enum SettingsText {
    /// `extra` is added only when there was no status line before.
    static func setCommand(_ command: String, in text: String, extra: [String: Bool] = [:]) throws -> String {
        let bytes = Array(text.utf8)
        let value = try encode(command)
        guard let root = members(of: bytes, at: firstBrace(bytes)) else { throw ClaudeConnection.Failure.unreadable }
        let edited: [UInt8]
        if let status = root.first(where: { $0.key == "statusLine" }) {
            guard let inner = members(of: bytes, at: status.value.lowerBound),
                  let old = inner.first(where: { $0.key == "command" }) else { throw ClaudeConnection.Failure.unsafeEdit }
            edited = bytes[..<old.value.lowerBound] + value + bytes[old.value.upperBound...]
        } else {
            let start = firstBrace(bytes)! + 1
            let more = extra.sorted { $0.key < $1.key }.map { "\"\($0.key)\": \($0.value), " }.joined()
            let block = Array("\n  \"statusLine\": {\"type\": \"command\", \(more)\"command\": ".utf8) + value + Array((root.isEmpty ? "}\n" : "},").utf8)
            edited = bytes[..<start] + block + bytes[start...]
        }
        return try checked(edited, from: text) { json in
            var status = json["statusLine"] as? [String: Any] ?? (extra as [String: Any]).merging(["type": "command"]) { _, new in new }
            status["command"] = command
            json["statusLine"] = status
        }
    }

    /// Used when there was no status line before Perch.
    static func removeStatusLine(from text: String) throws -> String {
        let bytes = Array(text.utf8)
        guard let root = members(of: bytes, at: firstBrace(bytes)),
              let index = root.firstIndex(where: { $0.key == "statusLine" }) else { throw ClaudeConnection.Failure.unsafeEdit }
        return try checked(cut(index, of: root, from: bytes), from: text) { $0["statusLine"] = nil }
    }

    /// Without one member or element, and the comma that went with it.
    private static func cut(_ index: Int, of all: [Member], from bytes: [UInt8]) -> [UInt8] {
        let start: Int, end: Int
        if index + 1 < all.count {
            (start, end) = (all[index].start, all[index + 1].start)
        } else {
            (start, end) = (index > 0 ? all[index - 1].value.upperBound : all[index].start, all[index].value.upperBound)
        }
        return Array(bytes[..<start] + bytes[end...])
    }

    // MARK: Hooks

    private static func groups(on event: String, in json: [String: Any]) -> [[String: Any]] {
        (json["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
    }
    private static func runs(_ command: String, _ group: [String: Any]) -> Bool {
        (group["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command }
    }

    static func hasHook(_ command: String, on event: String, in text: String) -> Bool {
        let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        return groups(on: event, in: json ?? [:]).contains { runs(command, $0) }
    }

    /// Goes first on its event. Hooks already there stay as they are.
    static func addHook(_ group: [String: Any], on event: String, in text: String) throws -> String {
        let bytes = Array(text.utf8)
        guard let open = firstBrace(bytes), let root = members(of: bytes, at: open) else { throw ClaudeConnection.Failure.unreadable }
        let value = String(decoding: try JSONSerialization.data(withJSONObject: group, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        let at: Int, block: String
        if let hooks = root.first(where: { $0.key == "hooks" }) {
            guard let events = members(of: bytes, at: hooks.value.lowerBound) else { throw ClaudeConnection.Failure.unsafeEdit }
            if let list = events.first(where: { $0.key == event }) {
                guard let groups = elements(of: bytes, at: list.value.lowerBound) else { throw ClaudeConnection.Failure.unsafeEdit }
                (at, block) = (list.value.lowerBound + 1, "\n      \(value)\(groups.isEmpty ? "" : ",")")
            } else {
                (at, block) = (hooks.value.lowerBound + 1, "\n    \"\(event)\": [\(value)]\(events.isEmpty ? "" : ",")")
            }
        } else {
            (at, block) = (open + 1, "\n  \"hooks\": {\"\(event)\": [\(value)]}\(root.isEmpty ? "" : ",")")
        }
        return try checked(Array(bytes[..<at]) + Array(block.utf8) + Array(bytes[at...]), from: text) { json in
            var hooks = json["hooks"] as? [String: Any] ?? [:]
            hooks[event] = [group] + (hooks[event] as? [Any] ?? [])
            json["hooks"] = hooks
        }
    }

    /// Takes out the group that runs `command`, and whatever is left empty by that.
    static func removeHook(_ command: String, on event: String, from text: String) throws -> String {
        let bytes = Array(text.utf8)
        guard let root = members(of: bytes, at: firstBrace(bytes)), let rootIndex = root.firstIndex(where: { $0.key == "hooks" }),
              let events = members(of: bytes, at: root[rootIndex].value.lowerBound), let eventIndex = events.firstIndex(where: { $0.key == event }),
              let groups = elements(of: bytes, at: events[eventIndex].value.lowerBound),
              let index = groups.firstIndex(where: { group in
                  let json = try? JSONSerialization.jsonObject(with: Data(bytes[group.value])) as? [String: Any]
                  // Someone put another command beside ours: that group is theirs now.
                  return json.map { runs(command, $0) && ($0["hooks"] as? [Any])?.count == 1 } ?? false
              }) else { throw ClaudeConnection.Failure.unsafeEdit }
        let edited = groups.count > 1 ? cut(index, of: groups, from: bytes)
            : events.count > 1 ? cut(eventIndex, of: events, from: bytes) : cut(rootIndex, of: root, from: bytes)
        return try checked(edited, from: text) { json in
            var hooks = json["hooks"] as? [String: Any] ?? [:]
            var list = hooks[event] as? [Any] ?? []
            list.remove(at: index)
            hooks[event] = list.isEmpty ? nil : list
            json["hooks"] = hooks.isEmpty ? nil : hooks
        }
    }

    /// Proves the result means exactly what was intended before anything is saved.
    private static func checked(_ edited: [UInt8], from original: String, expecting change: (inout [String: Any]) -> Void) throws -> String {
        guard var expected = try? JSONSerialization.jsonObject(with: Data(original.utf8)) as? [String: Any],
              let result = try? JSONSerialization.jsonObject(with: Data(edited)) as? [String: Any],
              let text = String(bytes: edited, encoding: .utf8) else { throw ClaudeConnection.Failure.unsafeEdit }
        change(&expected)
        guard NSDictionary(dictionary: expected).isEqual(to: result) else { throw ClaudeConnection.Failure.unsafeEdit }
        return text
    }

    private static func encode(_ string: String) throws -> [UInt8] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return Array(try encoder.encode(string))
    }

    private static func firstBrace(_ bytes: [UInt8]) -> Int? { bytes.firstIndex(of: UInt8(ascii: "{")) }

    private struct Member { let key: String; let start: Int; let value: Range<Int> }

    /// The direct members of the object that opens at `open`.
    private static func members(of bytes: [UInt8], at open: Int?) -> [Member]? { parts(of: bytes, at: open, keyed: true) }
    /// The direct elements of the array that opens at `open`. They have no keys.
    private static func elements(of bytes: [UInt8], at open: Int?) -> [Member]? { parts(of: bytes, at: open, keyed: false) }

    private static func parts(of bytes: [UInt8], at open: Int?, keyed: Bool) -> [Member]? {
        guard let open, open < bytes.count, bytes[open] == UInt8(ascii: keyed ? "{" : "[") else { return nil }
        var i = open + 1
        func skipSpace() { while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 } }
        func skipString() {
            i += 1
            while i < bytes.count, bytes[i] != UInt8(ascii: "\"") { i += bytes[i] == UInt8(ascii: "\\") ? 2 : 1 }
            i += 1
        }
        var found: [Member] = []
        while true {
            skipSpace()
            guard i < bytes.count else { return nil }
            if bytes[i] == UInt8(ascii: keyed ? "}" : "]") { return found }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            let start = i
            var key = ""
            if keyed {
                guard bytes[i] == UInt8(ascii: "\"") else { return nil }
                skipString()
                guard i <= bytes.count, let name = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) else { return nil }
                key = name
                skipSpace()
                guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { return nil }
                i += 1
                skipSpace()
            }
            let valueStart = i
            var depth = 0
            while i < bytes.count {
                switch bytes[i] {
                case UInt8(ascii: "\""): skipString(); continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"), UInt8(ascii: ","):
                    if depth == 0 { break }
                    if bytes[i] != UInt8(ascii: ",") { depth -= 1 }
                    i += 1
                    continue
                default: break
                }
                if depth == 0, [UInt8(ascii: "}"), UInt8(ascii: "]"), UInt8(ascii: ",")].contains(bytes[i]) { break }
                i += 1
            }
            guard i < bytes.count else { return nil }
            var valueEnd = i
            while valueEnd > valueStart, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[valueEnd - 1]) { valueEnd -= 1 }
            found.append(Member(key: key, start: start, value: valueStart..<valueEnd))
        }
    }
}
