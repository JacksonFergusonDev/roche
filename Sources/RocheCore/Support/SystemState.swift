import Darwin
import Foundation

/// Facts about this Mac that health checks need, so a Mac that just woke or an app that just started isn't blamed.
public enum SystemState {
    /// When the Mac last woke from sleep, or nil if it hasn't slept since it booted.
    public static func lastWake() -> TimeInterval? {
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.waketime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Double(time.tv_sec) + Double(time.tv_usec) / 1e6
    }

    /// When the running Roche app started, or nil if it isn't running. Lists every process, so it's for `rochectl`,
    /// not for anything on a timer.
    public static func runningAppStart() -> TimeInterval? {
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var starts: [TimeInterval] = []
        for pid in pids.prefix(Int(count)) where pid > 0 {
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard path.hasSuffix("/Roche.app/Contents/MacOS/Roche") else { continue }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            starts.append(Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
        }
        return starts.min()
    }
}
