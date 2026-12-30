import AppKit

enum TerminalJump {
    /// Walks up from the agent's process to the app that contains it.
    static func owningApp(of pid: pid_t) -> NSRunningApplication? {
        var current = pid
        for _ in 0..<20 where current > 1 {
            if let app = NSRunningApplication(processIdentifier: current), app.activationPolicy == .regular { return app }
            guard let parent = parent(of: current) else { return nil }
            current = parent
        }
        return nil
    }

    static func activate(pid: pid_t) {
        owningApp(of: pid)?.activate(options: .activateAllWindows)
        // Then to its own tab, in the terminals that can be told which.
        Task { await TerminalReply.focus(pid) }
    }

    static func ancestors(of pid: pid_t) -> [pid_t] {
        var found: [pid_t] = [], current = pid
        while found.count < 20, let next = parent(of: current), next > 1 { found.append(next); current = next }
        return found
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
