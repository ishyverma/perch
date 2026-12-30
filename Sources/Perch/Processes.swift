import Darwin
import Foundation

struct ProcessInfoLite {
    let pid: pid_t
    let parent: pid_t
    let name: String
    let startedAt: Date
    let hasTerminal: Bool
}

enum Processes {
    static func mine() -> [ProcessInfoLite] {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [] }
        // Headroom for processes started between the two calls.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).map { info in
            let start = info.kp_proc.p_starttime
            return ProcessInfoLite(
                pid: info.kp_proc.p_pid,
                parent: info.kp_eproc.e_ppid,
                name: withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) },
                startedAt: Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1e6),
                hasTerminal: info.kp_eproc.e_tdev != -1
            )
        }
    }

    /// Program path, then its arguments. Stops before the environment, which can hold secrets.
    static func arguments(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let count = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var fields = buffer[4..<size].split(separator: 0, omittingEmptySubsequences: true)
            .prefix(count + 1).map { String(decoding: $0, as: UTF8.self) }
        if fields.count > 1 { fields.remove(at: 1) } // argv[0] repeats the program
        return fields
    }

    /// One variable a process was started with. The others can hold secrets, so they are
    /// skipped over and never kept.
    static func variable(_ name: String, of pid: pid_t) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let count = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }), wanted = Array("\(name)=".utf8)
        return buffer[4..<size].split(separator: 0, omittingEmptySubsequences: true).dropFirst(count + 1)
            .first { $0.starts(with: wanted) }.map { String(decoding: $0.dropFirst(wanted.count), as: UTF8.self) }
    }

    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
