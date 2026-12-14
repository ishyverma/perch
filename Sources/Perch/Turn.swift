import Foundation

/// What an agent did since it was last spoken to, read from its own log.
struct Turn: Equatable {
    enum Tests { case passed, failed }

    /// The last thing it said.
    var message: String?
    var files: Set<String> = []
    var added = 0, removed = 0
    /// Nil unless a test command ran and its exit code can be trusted.
    var tests: Tests?
    /// A usage limit stopped it.
    var hitLimit = false
    /// The same command failing again and again.
    private(set) var failing: String?
    private(set) var failures = 0

    static let loop = 3
    var isLooping: Bool { failures >= Self.loop }

    mutating func ran(_ command: String, worked: Bool) {
        if worked {
            if command == failing { (failing, failures) = (nil, 0) }
        } else if command == failing {
            failures += 1
        } else {
            (failing, failures) = (command, 1)
        }
        if Self.isTest(command) { tests = worked ? .passed : .failed }
    }

    mutating func edited(_ path: String, _ change: (added: Int, removed: Int)) {
        files.insert(path)
        added += change.added
        removed += change.removed
    }

    /// In "npm test | tail", the exit code is tail's, so nothing is claimed about the tests.
    static func isTest(_ command: String) -> Bool {
        let plain = command.replacingOccurrences(of: "2>&1", with: "")
        if plain.contains(where: { "|;\n".contains($0) }) || plain.hasSuffix("&") { return false }
        let pattern = #"(^|&&\s*|\s)((npm|pnpm|yarn|bun|cargo|go|swift|dotnet|mvn|gradle|\./gradlew|make|mix|rails|deno|xcodebuild)\s+([\w:./-]+\s+){0,2}test(:\w+)?|pytest|jest|vitest( run)?|rspec|phpunit|\S*/test\.sh)(\s|$)"#
        return plain.range(of: pattern, options: .regularExpression) != nil
    }

    /// Lines that differ, once the parts that are the same at both ends are set aside.
    static func change(from old: String, to new: String) -> (added: Int, removed: Int) {
        func lines(_ text: String) -> [Substring] { text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false) }
        var a = lines(old)[...], b = lines(new)[...]
        while let x = a.first, x == b.first { a = a.dropFirst(); b = b.dropFirst() }
        while let x = a.last, x == b.last { a = a.dropLast(); b = b.dropLast() }
        return (b.count, a.count)
    }

    static func change(inDiff diff: String) -> (added: Int, removed: Int) {
        var change = (added: 0, removed: 0)
        for line in diff.split(separator: "\n") {
            if line.hasPrefix("+"), !line.hasPrefix("+++ ") { change.added += 1 }
            if line.hasPrefix("-"), !line.hasPrefix("--- ") { change.removed += 1 }
        }
        return change
    }
}
