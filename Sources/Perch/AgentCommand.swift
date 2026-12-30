import Foundation

/// Runs an agent's own command to ask it something. It answers with its own sign-in, which
/// Perch never sees.
enum AgentCommand {
    /// An app does not get the person's PATH, so look where these are usually installed.
    static func find(_ name: String, home: String = NSHomeDirectory(), also extra: [String] = []) -> String? {
        let files = FileManager.default, nvm = "\(home)/.nvm/versions/node"
        let versions = ((try? files.contentsOfDirectory(atPath: nvm)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin",
                       "\(home)/Library/pnpm", "\(home)/.asdf/shims", "\(home)/.local/share/mise/shims"] + versions.map { "\(nvm)/\($0)/bin" } + extra
        return folders.map { "\($0)/\(name)" }.first(where: files.isExecutableFile)
    }

    /// Starts it, says the first lines, and hands each JSON line it prints to `hear` until that
    /// returns an answer. Nil when it ends, fails or takes too long without one.
    static func talk<Answer>(to program: String, _ arguments: [String], environment: [String: String] = [:], saying lines: [String] = [],
                             timeout: TimeInterval = 25, hear: (_ json: [String: Any], _ say: (String) -> Bool) -> Answer?) -> Answer? {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.qualityOfService = .userInitiated
        // What an agent that started Perch left behind would confuse the one asked here.
        var all = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") }
        // Installed with npm, it needs the node beside it.
        all["PATH"] = [(program as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":")
        process.environment = all.merging(environment) { $1 }
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
        guard (try? process.run()) != nil else { return nil }
        defer {
            try? input.fileHandleForWriting.close()
            process.terminate()
        }
        // One that has already quit must not take Perch with it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        func say(_ text: String) -> Bool { (try? input.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))) != nil }
        guard lines.allSatisfy(say) else { return nil }

        let end = Date().addingTimeInterval(timeout), file = output.fileHandleForReading.fileDescriptor
        var pending = Data(), buffer = [UInt8](repeating: 0, count: 64 * 1024)
        func hears(_ line: Data) -> Answer? {
            (try? JSONSerialization.jsonObject(with: line) as? [String: Any]).flatMap { hear($0, say) }
        }
        while true {
            // Waits here and not in `read`, which would never return if a helper it left running kept the pipe open.
            var wait = pollfd(fd: file, events: Int16(POLLIN), revents: 0)
            let left = end.timeIntervalSinceNow
            guard left > 0 else { return nil }
            let ready = poll(&wait, 1, Int32(left * 1000) + 1)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = read(file, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return hears(pending) } // the last line may have no end
            pending.append(contentsOf: buffer[..<count])
            while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(pending[..<end])
                pending = Data(pending[(end + 1)...])
                if let answer = hears(line) { return answer }
            }
        }
    }
}
