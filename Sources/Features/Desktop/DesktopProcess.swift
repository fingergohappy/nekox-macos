import Darwin

/// Says whether an agent has made an event, as far as one can tell. Everybody else is let through: the user can work with a
/// remote desktop, a tool for the mouse, or an assistive app, and all of these are programs too.
enum DesktopProcess {
    typealias Look = (pid_t) -> (name: String, parent: pid_t)?

    /// Desktop control clicks from this process, and what an agent starts comes from Axon.
    static func isAgent(_ pid: pid_t, look: Look = look) -> Bool {
        pid == getpid() || isOfAxon(pid, look: look)
    }

    private static func isOfAxon(_ pid: pid_t, look: Look) -> Bool {
        var pid = pid
        // The processes can change meanwhile, and then this must not go round in circles.
        for _ in 0 ..< 64 {
            guard pid > 1, let process = look(pid) else { return false }
            if process.name == "axon" { return true }
            pid = process.parent
        }
        return false
    }

    /// Also for processes of other users.
    static func look(_ pid: pid_t) -> (name: String, parent: pid_t)? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, UInt32(query.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (name, info.kp_eproc.e_ppid)
    }
}
