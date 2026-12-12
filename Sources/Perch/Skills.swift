import Foundation

/// A skill installed for an agent on this Mac.
struct Skill: Identifiable, Equatable {
    let name: String
    let detail: String
    let agent: Agent
    /// Where it comes from: "Personal", a project, or a plugin.
    let source: String
    let file: URL

    var id: String { "\(agent.rawValue)|\(file.path)" }
}

/// Finds SKILL.md files. Reads only the top of each, and only when the tab is opened.
enum SkillLibrary {
    /// A folder whose subfolders each hold one skill.
    struct Shelf { let folder: URL; let agent: Agent; let source: String }

    static func load(sessions: [Session], home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     claudeFolders: [URL] = ClaudeSource.findConfigDirs()) -> [Skill] {
        var seen = Set<String>()
        return shelves(sessions: sessions, home: home, claudeFolders: claudeFolders).flatMap(read)
            // The same folder can be reached by a link, or from two sessions in one project.
            .filter { seen.insert("\($0.agent.rawValue)|\($0.file.resolvingSymlinksInPath().path)").inserted }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    private static func shelves(sessions: [Session], home: URL, claudeFolders: [URL]) -> [Shelf] {
        var shelves: [Shelf] = []
        for session in sessions {
            guard let folder = session.folder.map(URL.init(fileURLWithPath:)) else { continue }
            switch session.agent {
            case .claude: shelves.append(Shelf(folder: folder.appendingPathComponent(".claude/skills"), agent: .claude, source: session.project))
            case .codex: shelves.append(Shelf(folder: folder.appendingPathComponent(".agents/skills"), agent: .codex, source: session.project))
            default: break
            }
        }
        for folder in claudeFolders {
            shelves.append(Shelf(folder: folder.appendingPathComponent("skills"), agent: .claude, source: "Personal"))
            shelves += pluginShelves(in: folder)
        }
        shelves.append(Shelf(folder: home.appendingPathComponent(".agents/skills"), agent: .codex, source: "Personal"))
        shelves.append(Shelf(folder: home.appendingPathComponent(".codex/skills"), agent: .codex, source: "Personal"))
        shelves.append(Shelf(folder: home.appendingPathComponent(".codex/skills/.system"), agent: .codex, source: "Built in"))
        return shelves
    }

    private static func pluginShelves(in folder: URL) -> [Shelf] {
        func json(_ path: String) -> [String: Any] {
            let data = try? Data(contentsOf: folder.appendingPathComponent(path))
            return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        let enabled = json("settings.json")["enabledPlugins"] as? [String: Any] ?? [:]
        let plugins = json("plugins/installed_plugins.json")["plugins"] as? [String: Any] ?? [:]
        return plugins.flatMap { id, installs -> [Shelf] in
            guard enabled[id] as? Bool == true, let installs = installs as? [[String: Any]] else { return [] }
            return installs.compactMap { $0["installPath"] as? String }.map {
                Shelf(folder: URL(fileURLWithPath: $0).appendingPathComponent("skills"), agent: .claude,
                      source: id.components(separatedBy: "@")[0])
            }
        }
    }

    private static func read(_ shelf: Shelf) -> [Skill] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: shelf.folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.compactMap { name in
            let file = shelf.folder.appendingPathComponent(name).appendingPathComponent("SKILL.md")
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            let top = (try? handle.read(upToCount: 8192)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let fields = frontMatter(top)
            return Skill(name: fields["name"] ?? name, detail: fields["description"] ?? "", agent: shelf.agent,
                         source: shelf.source, file: file)
        }
    }

    /// The few YAML forms skills use: plain, quoted, and folded over several lines.
    static func frontMatter(_ text: String) -> [String: String] {
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var fields: [String: String] = [:]
        var key: String?
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" { break }
            if let first = line.first, !first.isWhitespace, let colon = line.firstIndex(of: ":") {
                key = String(line[..<colon])
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields[key!] = [">", ">-", ">+", "|", "|-", "|+"].contains(value) ? "" : value
            } else if let key, !trimmed.isEmpty {
                fields[key] = [fields[key] ?? "", trimmed].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        return fields.mapValues { value in
            guard value.count > 1, let quote = value.first, quote == "\"" || quote == "'", value.last == quote else { return value }
            let inner = String(value.dropFirst().dropLast())
            return quote == "\"" ? inner.replacingOccurrences(of: "\\\"", with: "\"") : inner.replacingOccurrences(of: "''", with: "'")
        }
    }
}
