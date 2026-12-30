import AppKit

/// Reaches the exact terminal an agent runs in: types there, presses Escape there, or brings
/// it forward. Where typing is not possible, the text goes on the clipboard instead.
enum TerminalReply {
    enum Outcome: Equatable { case sent, copied, failed }

    /// With `fallsBack` off, nothing else happens when typing is not possible.
    static func send(_ text: String, to session: Session, fallsBack: Bool = true) async -> Outcome {
        // One line: a line break would send it early.
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if await act(.type(line), on: session.pid) { return .sent }
        guard fallsBack else { return .failed }
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(line, forType: .string)
            TerminalJump.activate(pid: session.pid)
        }
        return .copied
    }

    /// Escape is how every agent here is told to stop.
    static func stop(_ session: Session) async -> Bool { await act(.escape, on: session.pid) }

    /// Brings its own tab or pane forward. The app itself must already be on its way.
    static func focus(_ pid: pid_t) async { _ = await act(.focus, on: pid) }

    /// Apps run agents too, but there is nowhere in them to type.
    static func canType(to session: Session) -> Bool { session.mac == nil && session.state != .open && tty(of: session.pid) != nil }

    enum Act: Equatable {
        case type(String), escape, focus
        var verb: String { switch self { case .type: "type"; case .escape: "escape"; case .focus: "focus" } }
        var text: String { if case .type(let text) = self { text } else { "" } }
    }

    private static func act(_ act: Act, on pid: pid_t) async -> Bool {
        guard let tty = tty(of: pid) else { return false }
        let app = await MainActor.run { TerminalJump.owningApp(of: pid)?.bundleIdentifier }
        if let done = await tmux(act, on: tty) { return done }
        // Everything is passed as an argument, never as part of the script.
        let script: String, place: String
        switch app {
        case "com.apple.Terminal": (script, place) = (terminal, tty)
        case "com.googlecode.iterm2": (script, place) = (iterm, tty)
        case "com.mitchellh.ghostty": (script, place) = (ghostty, tty)
        case let app? where app.hasPrefix("com.cmuxterm."):
            guard let surface = Processes.variable("CMUX_SURFACE_ID", of: pid) else { return false }
            (script, place) = (cmux(app), surface)
        default: return false
        }
        return await run("/usr/bin/osascript", ["-e", script, act.verb, act.text, place])?.contains("done") ?? false
    }

    /// Nil when the agent is not in tmux.
    private static func tmux(_ act: Act, on tty: String) async -> Bool? {
        guard let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first(where: FileManager.default.isExecutableFile),
              let panes = await run(tmux, ["list-panes", "-a", "-F", "#{pane_tty} #{pane_id}"]),
              let pane = panes.split(separator: "\n").first(where: { $0.hasPrefix(tty + " ") })?.split(separator: " ").last.map(String.init) else { return nil }
        switch act {
        case .type(let line):
            guard await run(tmux, ["send-keys", "-t", pane, "-l", "--", line]) != nil else { return false }
            // Agents take fast input as a paste, where Return is only a new line.
            try? await Task.sleep(for: .milliseconds(250))
            return await run(tmux, ["send-keys", "-t", pane, "Enter"]) != nil
        case .escape: return await run(tmux, ["send-keys", "-t", pane, "Escape"]) != nil
        case .focus: return await run(tmux, ["select-window", "-t", pane, ";", "select-pane", "-t", pane]) != nil
        }
    }

    // "line" and "app" cannot be used as names in these: AppleScript has its own idea of what they mean.

    private static let terminal = """
    on run {verb, theText, place}
      tell application "Terminal"
        repeat with w in windows
          repeat with t in tabs of w
            if tty of t is place then
              if verb is "type" then
                do script theText in t
                delay 0.3
                do script "" in t
              else if verb is "focus" then
                set selected of t to true
                set index of w to 1
              else
                return "cannot"
              end if
              return "done"
            end if
          end repeat
        end repeat
      end tell
    end run
    """
    private static let iterm = """
    on run {verb, theText, place}
      tell application "iTerm2"
        repeat with w in windows
          repeat with t in tabs of w
            repeat with s in sessions of t
              if tty of s is place then
                if verb is "type" then
                  tell s to write text theText newline no
                  delay 0.3
                  tell s to write text ""
                else if verb is "escape" then
                  tell s to write text (character id 27) newline no
                else
                  select w
                  select t
                  select s
                end if
                return "done"
              end if
            end repeat
          end repeat
        end repeat
      end tell
    end run
    """
    private static let ghostty = """
    on run {verb, theText, place}
      tell application "Ghostty"
        repeat with t in terminals
          if tty of t is place then
            if verb is "type" then
              input text theText to t
              delay 0.25
              send key "enter" to t
            else if verb is "escape" then
              send key "escape" to t
            else
              focus t
            end if
            return "done"
          end if
        end repeat
      end tell
    end run
    """
    /// Its builds have an id each, and a script has to name the one it talks to.
    private static func cmux(_ id: String) -> String {
        """
        on run {verb, theText, place}
          tell application id "\(id.filter { $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) })"
            repeat with t in terminals
              if id of t is place then
                if verb is "type" then
                  input text theText to t
                  delay 0.25
                  perform action "text:\\\\r" on t
                else if verb is "escape" then
                  perform action "text:\\\\x1b" on t
                else
                  focus t
                end if
                return "done"
              end if
            end repeat
          end tell
        end run
        """
    }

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
