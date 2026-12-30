import Foundation

/// Follows a log that only grows, returning each complete line once.
struct LogReader {
    /// On first read, start this close to the end instead of reading the whole file.
    private var firstRead: UInt64 = 1024 * 1024
    private var startedLate = false

    let url: URL
    private var offset: UInt64?
    private var partial = Data()

    init(url: URL) { self.url = url }

    /// Starts again from further back, for when the end of the log held nothing useful.
    /// False when the whole file has been read.
    mutating func lookFurtherBack() -> Bool {
        guard startedLate else { return false }
        firstRead *= 8
        offset = nil
        return true
    }

    mutating func newLines() -> [Data] {
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return [] }

        var skipsFirstLine = false
        if offset == nil || size < offset! {
            offset = size > firstRead ? size - firstRead : 0
            skipsFirstLine = offset! > 0
            startedLate = skipsFirstLine
            partial = Data()
        }
        guard size > offset!, (try? file.seek(toOffset: offset!)) != nil,
              let data = try? file.read(upToCount: Int(size - offset!)) else { return [] }
        offset! += UInt64(data.count)

        partial.append(data)
        guard let end = partial.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
        var lines = partial[..<end].split(separator: UInt8(ascii: "\n")).map { Data($0) }
        partial = Data(partial[partial.index(after: end)...])
        if skipsFirstLine, !lines.isEmpty { lines.removeFirst() }
        return lines
    }
}

/// Files a session edited, and when.
struct Edits: Equatable {
    /// Two agents in one file this close together are in each other's way.
    static let window: TimeInterval = 10 * 60

    private(set) var files: [String: Date] = [:]

    mutating func add(_ path: String, at date: Date, folder: String? = nil) {
        let full = path.hasPrefix("/") ? path : ((folder ?? "") as NSString).appendingPathComponent(path)
        let key = (full as NSString).standardizingPath
        files[key] = max(date, files[key] ?? .distantPast)
    }

    mutating func prune(now: Date = Date()) {
        files = files.filter { now.timeIntervalSince($0.value) < Self.window }
    }
}

enum LogTime {
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    static func parse(_ value: Any?) -> Date? { (value as? String).flatMap { try? style.parse($0) } }
    /// With or without parts of a second, and any time zone.
    static func moment(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let format = ISO8601DateFormatter()
        if let date = format.date(from: text) { return date }
        format.formatOptions.insert(.withFractionalSeconds)
        return format.date(from: text)
    }
}
