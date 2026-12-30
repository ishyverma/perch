import Foundation

/// Something Claude Code wants to do, waiting for a yes or no.
struct Approval: Identifiable, Equatable {
    /// After this long the notch stops asking. The terminal asks the whole time, and
    /// answering there takes the question away here.
    static let patience: TimeInterval = 30 * 60
    /// Longer than this cannot be judged in the notch.
    static let longest = 20_000

    let id: UUID
    let sessionId: String
    let project: String
    let tool: String
    /// Everything that would run or change. Never shortened.
    let detail: String
    /// What the agent says it is for. Its own words, so never shown in place of `detail`.
    let reason: String?
    /// Asked by Claude, when this is a question and not a permission.
    let questions: [Question]
    /// The request as it came.
    let input: Data

    /// What Claude wants to do, when it has planned something.
    var plan: String? { tool == "ExitPlanMode" ? detail : nil }
    /// A few words for the drop.
    var summary: String { !questions.isEmpty ? "Has a question" : plan != nil ? "Plan is ready" : "Allow or deny" }

    var title: String {
        switch tool {
        case "Bash": "Run this command?"
        case "Edit", "MultiEdit", "NotebookEdit": "Make this edit?"
        case "Write": "Write this file?"
        case "WebFetch": "Open this page?"
        default: "Use \(tool.components(separatedBy: "__").last ?? tool)?"
        }
    }

    /// Nil for what only the terminal can answer.
    init?(_ request: Data, id: UUID = UUID()) {
        guard let json = try? JSONSerialization.jsonObject(with: request) as? [String: Any],
              let tool = json["tool_name"] as? String, let input = json["tool_input"] as? [String: Any],
              let session = json["session_id"] as? String else { return nil }
        let questions = tool == "AskUserQuestion" ? Question.read(input) : []
        guard let questions else { return nil }
        let detail = Self.visible(Self.describe(tool, input))
        guard !detail.isEmpty, detail.count <= Self.longest else { return nil }
        self.id = id
        self.tool = tool
        self.questions = questions
        self.input = (try? JSONSerialization.data(withJSONObject: input)) ?? Data()
        sessionId = session
        project = ((json["cwd"] as? String ?? "Claude") as NSString).lastPathComponent
        reason = (input["description"] as? String).map(Self.visible)
        self.detail = detail
    }

    private static func describe(_ tool: String, _ input: [String: Any]) -> String {
        func text(_ key: String) -> String? { input[key] as? String }
        func marked(_ mark: String, _ text: String) -> String {
            text.isEmpty ? "" : text.split(separator: "\n", omittingEmptySubsequences: false).map { "\(mark) \($0)" }.joined(separator: "\n")
        }
        switch tool {
        case "Bash":
            guard let command = text("command") else { break }
            // Anything beyond the command itself, such as leaving the sandbox, changes the answer.
            let rest = input.filter { !["command", "description", "timeout"].contains($0.key) }
            return rest.isEmpty ? command : command + "\n\n" + pretty(rest)
        case "Edit":
            guard let path = text("file_path"), let old = text("old_string"), let new = text("new_string") else { break }
            let every = input["replace_all"] as? Bool == true ? " (every match)" : ""
            return [path + every, marked("-", old), marked("+", new)].filter { !$0.isEmpty }.joined(separator: "\n")
        case "Write":
            guard let path = text("file_path"), let content = text("content") else { break }
            return path + "\n" + marked("+", content)
        case "ExitPlanMode": return text("plan") ?? ""
        default: break
        }
        return pretty(input)
    }

    private static func pretty(_ input: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Invisible and direction-changing characters can make a command look like another one.
    static func visible(_ text: String) -> String {
        var shown = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse:
                shown += "\\u{\(String(scalar.value, radix: 16))}"
            default: shown.unicodeScalars.append(scalar)
            }
        }
        return shown
    }

    enum Answer: Equatable {
        case allow, deny
        /// An answer to a question, or a wish, ready to hand over.
        case decision(String)
        /// No decision: Claude asks in the terminal.
        case terminal

        var reply: String {
            switch self {
            case .allow: #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
            case .deny: #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied by the user, from Perch."}}}"#
            case .decision(let reply): reply
            case .terminal: ""
            }
        }
    }
}

/// Listens for `perch-status --ask`. Each caller waits on its connection until it is
/// answered, and gives up by closing it. State is confined to `queue`.
final class ApprovalServer: @unchecked Sendable {
    private struct Caller { let socket: Int32; let source: DispatchSourceRead; var data = Data(); var id: UUID? }

    private let queue = DispatchQueue(label: "perch.approvals", qos: .userInitiated)
    private let path: String
    private let onAsk: (Approval) -> Void
    /// Answered in the terminal, or no longer waiting.
    private let onGone: (UUID) -> Void
    private var listener: DispatchSourceRead?
    private var callers: [Int32: Caller] = [:]

    static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Perch/ask.sock").path
    }

    init(path: String = ApprovalServer.defaultPath, onAsk: @escaping (Approval) -> Void, onGone: @escaping (UUID) -> Void) {
        (self.path, self.onAsk, self.onGone) = (path, onAsk, onGone)
    }

    func start() {
        queue.async { [self] in
            guard listener == nil, let socket = Self.listen(at: path) else { return }
            let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
            source.setEventHandler { [weak self] in self?.accept(from: socket) }
            source.setCancelHandler { close(socket) }
            source.resume()
            listener = source
        }
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            callers.keys.forEach(drop)
            unlink(path)
        }
    }

    func answer(_ id: UUID, _ answer: Approval.Answer) {
        queue.async { [self] in
            guard let caller = callers.values.first(where: { $0.id == id }) else { return }
            let reply = Array(answer.reply.utf8)
            Self.write(reply, to: caller.socket)
            callers[caller.socket]?.id = nil
            drop(caller.socket)
        }
    }

    /// An answer repeats the question, so it can be larger than the socket takes at once.
    private static func write(_ bytes: [UInt8], to socket: Int32) {
        var rest = bytes[...], tries = 0
        while !rest.isEmpty, tries < 200 {
            let count = rest.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, $0.count) }
            if count > 0 { rest = rest.dropFirst(count) } else if count < 0, errno == EAGAIN || errno == EINTR { tries += 1; usleep(5_000) } else { return }
        }
    }

    private static func listen(at path: String) -> Int32? {
        let folder = (path as NSString).deletingLastPathComponent
        // Only this user can enter the folder, so only this user can ask or answer.
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder, 0o700) == 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        unlink(path) // left by a Perch that did not quit properly
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard isBound == 0, chmod(path, 0o600) == 0, Darwin.listen(socket, 16) == 0 else { close(socket); return nil }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        return socket
    }

    private func accept(from listener: Int32) {
        let socket = Darwin.accept(listener, nil, nil)
        guard socket >= 0 else { return }
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        source.setEventHandler { [weak self] in self?.read(from: socket) }
        source.setCancelHandler { close(socket) }
        callers[socket] = Caller(socket: socket, source: source)
        source.resume()
    }

    private func read(from socket: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = Darwin.read(socket, &buffer, buffer.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0, callers[socket]?.id == nil else {
            if count <= 0 { drop(socket) }
            return
        }
        callers[socket]?.data.append(contentsOf: buffer[..<count])
        guard let data = callers[socket]?.data, data.count < 8 << 20 else { return drop(socket) }
        // A zero byte, which JSON never holds, ends the request.
        guard let end = data.firstIndex(of: 0) else { return }
        guard let approval = Approval(data[..<end]) else { return drop(socket) }
        callers[socket]?.id = approval.id
        callers[socket]?.data = Data()
        DispatchQueue.main.async { self.onAsk(approval) }
        queue.asyncAfter(deadline: .now() + Approval.patience) { [weak self] in
            if self?.callers[socket]?.id == approval.id { self?.drop(socket) }
        }
    }

    private func drop(_ socket: Int32) {
        guard let caller = callers.removeValue(forKey: socket) else { return }
        caller.source.cancel()
        if let id = caller.id { DispatchQueue.main.async { self.onGone(id) } }
    }
}
