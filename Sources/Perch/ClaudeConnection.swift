import Foundation

/// Connects Perch to Claude Code's status line, and undoes it.
///
/// Only the text of `statusLine.command` changes. The rest of settings.json
/// keeps its exact bytes, and the user's own command still runs.
struct ClaudeConnection {
    enum Failure: LocalizedError {
        case unreadable, unsafeEdit, notConnected, helperMissing
        var errorDescription: String? {
            switch self {
            case .unreadable: "Claude's settings file could not be read. Nothing was changed."
            case .unsafeEdit: "Perch could not make this change safely. Nothing was changed."
            case .notConnected: "Claude is not connected to Perch."
            case .helperMissing: "Part of Perch is missing. Build or install it again."
            }
        }
    }

    let configDir: URL
    var support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Perch")

    private var settings: URL { configDir.appendingPathComponent("settings.json").resolvingSymlinksInPath() }
    private var helper: URL { support.appendingPathComponent("bin/perch-status") }
    var folder: URL { support.appendingPathComponent("claude/\(configDir.lastPathComponent)") }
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
        let files = FileManager.default
        guard files.isExecutableFile(atPath: helperSource.path) else { throw Failure.helperMissing }
        let edited = try SettingsText.setCommand(command, in: text)

        let privately: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: privately)
        try files.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: privately)
        // Outside the app, so moving or deleting Perch does not break the status line.
        let fresh = helper.appendingPathExtension("new")
        try? files.removeItem(at: fresh)
        try files.copyItem(at: helperSource, to: fresh)
        _ = try files.replaceItemAt(helper, withItemAt: fresh)

        try write(text, to: backup)
        try write(original ?? "", to: savedCommand)
        try replaceSettings(with: edited)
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
    static func setCommand(_ command: String, in text: String) throws -> String {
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
            let block = Array("\n  \"statusLine\": {\"type\": \"command\", \"command\": ".utf8) + value + Array((root.isEmpty ? "}\n" : "},").utf8)
            edited = bytes[..<start] + block + bytes[start...]
        }
        return try checked(edited, from: text) { json in
            var status = json["statusLine"] as? [String: Any] ?? ["type": "command"]
            status["command"] = command
            json["statusLine"] = status
        }
    }

    /// Used when there was no status line before Perch.
    static func removeStatusLine(from text: String) throws -> String {
        let bytes = Array(text.utf8)
        guard let root = members(of: bytes, at: firstBrace(bytes)),
              let index = root.firstIndex(where: { $0.key == "statusLine" }) else { throw ClaudeConnection.Failure.unsafeEdit }
        let start: Int, end: Int
        if index + 1 < root.count {
            (start, end) = (root[index].start, root[index + 1].start)
        } else {
            (start, end) = (index > 0 ? root[index - 1].value.upperBound : root[index].start, root[index].value.upperBound)
        }
        return try checked(Array(bytes[..<start] + bytes[end...]), from: text) { $0["statusLine"] = nil }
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
    private static func members(of bytes: [UInt8], at open: Int?) -> [Member]? {
        guard let open, open < bytes.count, bytes[open] == UInt8(ascii: "{") else { return nil }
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
            if bytes[i] == UInt8(ascii: "}") { return found }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            guard bytes[i] == UInt8(ascii: "\"") else { return nil }
            let start = i
            skipString()
            guard i <= bytes.count, let key = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<i])) else { return nil }
            skipSpace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { return nil }
            i += 1
            skipSpace()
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
