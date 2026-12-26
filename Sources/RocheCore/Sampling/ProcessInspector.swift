import Darwin

/// A process's place in the process tree.
public struct ProcessDetails: Sendable, Equatable {
    public var parentPID: Int32
    /// Microseconds since 1970. Nil for another user's process, which only tells us its parent.
    public var startTime: UInt64?

    public init(parentPID: Int32, startTime: UInt64?) {
        self.parentPID = parentPID
        self.startTime = startTime
    }
}

/// Reads what `OriginResolver` needs to know about one process. Every call returns nil when the process has gone or
/// macOS won't say.
public protocol ProcessInspector: Sendable {
    func details(_ pid: Int32) -> ProcessDetails?
    func path(_ pid: Int32) -> String?
    func workingDirectory(_ pid: Int32) -> String?
    /// The sampler's `ProcessRecord.startAbsTime`, to tell a reused pid from the process that was sampled.
    func startAbsTime(_ pid: Int32) -> UInt64?
}

/// Reads processes with `proc_pidinfo`.
public struct DarwinProcessInspector: ProcessInspector {
    public init() {}

    public func details(_ pid: Int32) -> ProcessDetails? {
        var full = proc_bsdinfo()
        if Self.read(pid, PROC_PIDTBSDINFO, into: &full) {
            return ProcessDetails(
                parentPID: Int32(bitPattern: full.pbi_ppid),
                startTime: full.pbi_start_tvsec * 1_000_000 + full.pbi_start_tvusec)
        }
        // Terminals start shells through `login`, which runs as root. The short form is readable for any process,
        // so the walk can carry on to the terminal.
        var short = proc_bsdshortinfo()
        guard Self.read(pid, PROC_PIDT_SHORTBSDINFO, into: &short) else { return nil }
        return ProcessDetails(parentPID: Int32(bitPattern: short.pbsi_ppid), startTime: nil)
    }

    public func path(_ pid: Int32) -> String? { DarwinProcessSampler.path(pid) }

    public func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        guard Self.read(pid, PROC_PIDVNODEPATHINFO, into: &info) else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    public func startAbsTime(_ pid: Int32) -> UInt64? { DarwinProcessSampler.rusage(pid)?.ri_proc_start_abstime }

    private static func read<Info>(_ pid: Int32, _ flavor: Int32, into info: inout Info) -> Bool {
        let size = Int32(MemoryLayout<Info>.size)
        return withUnsafeMutableBytes(of: &info) { proc_pidinfo(pid, flavor, 0, $0.baseAddress, size) } == size
    }
}
