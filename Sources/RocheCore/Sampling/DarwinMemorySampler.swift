import Darwin
import Foundation

/// Reads memory signals with sysctl and `host_statistics64`. Every call is a few cheap system calls.
public struct DarwinMemorySampler: MemorySampler {
    private let host: mach_port_t
    private let pageSize: UInt64
    private let physicalBytes: UInt64
    private let clock: any WallClock

    public init(clock: any WallClock = SystemClock()) {
        // mach_host_self() returns a send right each call; take it once.
        let host = mach_host_self()
        self.host = host
        var size: vm_size_t = 0
        if host_page_size(host, &size) != KERN_SUCCESS || size == 0 { size = vm_size_t(getpagesize()) }
        pageSize = UInt64(size)
        physicalBytes = Sysctl.uint64("hw.memsize") ?? 0
        self.clock = clock
    }

    public func read() throws -> MemoryReading {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw SamplingError("host_statistics64 failed: \(result)") }

        let pressure = PressureLevel(rawLevel: Int(Sysctl.int32("kern.memorystatus_vm_pressure_level") ?? 1))
        var swap = xsw_usage()
        _ = Sysctl.read("vm.swapusage", into: &swap)

        let counters = VMCounters(
            swapInBytes: stats.swapins &* pageSize,
            swapOutBytes: stats.swapouts &* pageSize,
            compressionBytes: stats.compressions &* pageSize,
            decompressionBytes: stats.decompressions &* pageSize,
            pageInBytes: stats.pageins &* pageSize
        )
        return MemoryReading(
            time: clock.now().timeIntervalSince1970,
            pressure: pressure,
            counters: counters,
            compressorBytes: UInt64(stats.compressor_page_count) &* pageSize,
            swapUsedBytes: swap.xsu_used,
            swapTotalBytes: swap.xsu_total,
            physicalBytes: physicalBytes
        )
    }
}

enum Sysctl {
    static func read<T>(_ name: String, into value: inout T) -> Bool {
        var size = MemoryLayout<T>.size
        return withUnsafeMutablePointer(to: &value) { sysctlbyname(name, $0, &size, nil, 0) } == 0
    }

    static func int32(_ name: String) -> Int32? {
        var value: Int32 = 0
        return read(name, into: &value) ? value : nil
    }

    static func uint64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        return read(name, into: &value) ? value : nil
    }
}
