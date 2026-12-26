import Darwin
import Foundation
import Synchronization

/// Lists processes with libproc and reads each one's physical footprint, the number in Activity Monitor's
/// Memory column. Paths are cached by pid and start time, so steady-state sampling is one rusage call per process.
public final class DarwinProcessSampler: ProcessSampler, Sendable {
    private struct CacheKey: Hashable {
        var pid: Int32
        var start: UInt64
    }

    private let pathCache = Mutex<[CacheKey: String]>([:])

    public init() {}

    public func read() -> (processes: [ProcessRecord], skipped: Int) {
        let pids = Self.allPIDs()
        var records: [ProcessRecord] = []
        records.reserveCapacity(pids.count)
        var skipped = 0
        var seen = Set<CacheKey>()

        pathCache.withLock { pathCache in
            for pid in pids where pid > 0 {
                guard let usage = Self.rusage(pid) else {
                    skipped += 1
                    continue
                }
                let key = CacheKey(pid: pid, start: usage.ri_proc_start_abstime)
                seen.insert(key)
                let path: String
                if let cached = pathCache[key] {
                    path = cached
                } else if let resolved = Self.path(pid) {
                    path = resolved
                    pathCache[key] = resolved
                } else {
                    skipped += 1
                    continue
                }
                records.append(
                    ProcessRecord(
                        pid: pid, path: path, footprintBytes: usage.ri_phys_footprint,
                        startAbsTime: usage.ri_proc_start_abstime))
            }
            pathCache = pathCache.filter { seen.contains($0.key) }
        }
        return (records, skipped)
    }

    static func allPIDs() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count)))
    }

    static func rusage(_ pid: Int32) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return result == 0 ? info : nil
    }

    static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
