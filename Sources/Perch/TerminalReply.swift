import AppKit

/// Types into the terminal an agent runs in. Where that is not possible, the text goes on
/// the clipboard and the terminal comes forward.
enum TerminalReply {
    enum Outcome: Equatable { case sent, copied }

    static func send(_ text: String, to session: Session) async -> Outcome {
        // One line: a line break would send it early.
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let app = await MainActor.run { TerminalJump.owningApp(of: session.pid)?.bundleIdentifier }
        if let tty = tty(of: session.pid), await type(line, on: tty, app: app) { return .sent }
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
            TerminalJump.activate(pid: session.pid)
        }
        return .copied
    }

    private static func type(_ line: String, on tty: String, app: String?) async -> Bool {
        if let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first(where: FileManager.default.isExecutableFile),
           let panes = await run(tmux, ["list-panes", "-a", "-F", "#{pane_tty} #{pane_id}"]),
           let pane = panes.split(separator: "\n").first(where: { $0.hasPrefix(tty + " ") })?.split(separator: " ").last {
            guard await run(tmux, ["send-keys", "-t", String(pane), "-l", "--", line]) != nil else { return false }
            // Agents take fast input as a paste, where Return is only a new line.
            try? await Task.sleep(for: .milliseconds(250))
            return await run(tmux, ["send-keys", "-t", String(pane), "Enter"]) != nil
        }
        // The text is passed as an argument, never as part of the script.
        switch app {
        case "com.apple.Terminal":
            return await run("/usr/bin/osascript", ["-e", terminal, line, tty])?.contains("sent") ?? false
        case "com.googlecode.iterm2":
            return await run("/usr/bin/osascript", ["-e", iterm, line, tty])?.contains("sent") ?? false
        default: return false
        }
    }

    private static let terminal = """
    on run {line, wanted}
      tell application "Terminal"
        repeat with w in windows
          repeat with t in tabs of w
            if tty of t is wanted then
              do script line in t
              delay 0.3
              do script "" in t
              return "sent"
            end if
          end repeat
        end repeat
      end tell
    end run
    """
    private static let iterm = """
    on run {line, wanted}
      tell application "iTerm2"
        repeat with w in windows
          repeat with t in tabs of w
            repeat with s in sessions of t
              if tty of s is wanted then
                tell s to write text line newline no
                delay 0.3
                tell s to write text ""
                return "sent"
              end if
            end repeat
          end repeat
        end repeat
      end tell
    end run
    """

    static func tty(of pid: pid_t) -> String? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_tdev != -1,
              let name = devname(info.kp_eproc.e_tdev, S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// Its output, or nil when it failed.
    private static func run(_ program: String, _ arguments: [String]) async -> String? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: program)
                process.arguments = arguments
                (process.standardOutput, process.standardError) = (output, FileHandle.nullDevice)
                guard (try? process.run()) != nil else { return done.resume(returning: nil) }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                done.resume(returning: process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
            }
        }
    }
}
