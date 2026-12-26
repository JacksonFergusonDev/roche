import Foundation

/// The kernel's memory pressure level, as Activity Monitor's pressure graph shows it.
public enum PressureLevel: Int, Codable, Sendable, Comparable, CustomStringConvertible {
    case normal = 1
    case warning = 2
    case critical = 4

    public init(rawLevel: Int) {
        switch rawLevel {
        case 4...: self = .critical
        case 2...: self = .warning
        default: self = .normal
        }
    }

    public static func < (lhs: PressureLevel, rhs: PressureLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String {
        switch self {
        case .normal: "normal"
        case .warning: "warning"
        case .critical: "critical"
        }
    }
}

/// Cumulative VM counters, already converted from pages to bytes.
public struct VMCounters: Codable, Sendable, Equatable {
    public var swapInBytes: UInt64
    public var swapOutBytes: UInt64
    public var compressionBytes: UInt64
    public var decompressionBytes: UInt64
    public var pageInBytes: UInt64

    public init(
        swapInBytes: UInt64, swapOutBytes: UInt64, compressionBytes: UInt64, decompressionBytes: UInt64,
        pageInBytes: UInt64
    ) {
        self.swapInBytes = swapInBytes
        self.swapOutBytes = swapOutBytes
        self.compressionBytes = compressionBytes
        self.decompressionBytes = decompressionBytes
        self.pageInBytes = pageInBytes
    }
}

/// One raw reading of the system memory signals. Counters are cumulative since boot.
public struct MemoryReading: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var pressure: PressureLevel
    public var counters: VMCounters
    public var compressorBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var physicalBytes: UInt64

    public init(
        time: TimeInterval, pressure: PressureLevel, counters: VMCounters, compressorBytes: UInt64,
        swapUsedBytes: UInt64, swapTotalBytes: UInt64, physicalBytes: UInt64
    ) {
        self.time = time
        self.pressure = pressure
        self.counters = counters
        self.compressorBytes = compressorBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.physicalBytes = physicalBytes
    }
}

/// A memory sample with counter deltas turned into per-second rates. This is what Roche stores and detects on.
public struct MemorySample: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var pressure: PressureLevel
    public var swapInRate: Double
    public var swapOutRate: Double
    public var compressionRate: Double
    public var decompressionRate: Double
    public var pageInRate: Double
    public var compressorBytes: UInt64
    public var swapUsedBytes: UInt64
    public var physicalBytes: UInt64

    /// Combined swap-ins and swap-outs in bytes per second, the core thrashing signal.
    public var swapRate: Double { swapInRate + swapOutRate }

    public init(
        time: TimeInterval, pressure: PressureLevel, swapInRate: Double, swapOutRate: Double,
        compressionRate: Double = 0, decompressionRate: Double = 0, pageInRate: Double = 0,
        compressorBytes: UInt64 = 0, swapUsedBytes: UInt64 = 0, physicalBytes: UInt64 = 0
    ) {
        self.time = time
        self.pressure = pressure
        self.swapInRate = swapInRate
        self.swapOutRate = swapOutRate
        self.compressionRate = compressionRate
        self.decompressionRate = decompressionRate
        self.pageInRate = pageInRate
        self.compressorBytes = compressorBytes
        self.swapUsedBytes = swapUsedBytes
        self.physicalBytes = physicalBytes
    }

    /// Rates between two readings. Returns nil when the readings are not in time order.
    /// A counter that went backwards (it shouldn't, but a reboot between readings would) counts as zero.
    public init?(from previous: MemoryReading, to current: MemoryReading) {
        let elapsed = current.time - previous.time
        guard elapsed > 0 else { return nil }
        func rate(_ path: KeyPath<VMCounters, UInt64>) -> Double {
            let now = current.counters[keyPath: path]
            let before = previous.counters[keyPath: path]
            return now >= before ? Double(now - before) / elapsed : 0
        }
        self.init(
            time: current.time,
            pressure: current.pressure,
            swapInRate: rate(\.swapInBytes),
            swapOutRate: rate(\.swapOutBytes),
            compressionRate: rate(\.compressionBytes),
            decompressionRate: rate(\.decompressionBytes),
            pageInRate: rate(\.pageInBytes),
            compressorBytes: current.compressorBytes,
            swapUsedBytes: current.swapUsedBytes,
            physicalBytes: current.physicalBytes
        )
    }
}

/// One process as the process sampler saw it.
public struct ProcessRecord: Codable, Sendable, Equatable {
    public var pid: Int32
    public var path: String
    public var footprintBytes: UInt64
    /// When the process started, in `mach_absolute_time` units. With the pid it identifies the process.
    public var startAbsTime: UInt64?

    public init(pid: Int32, path: String, footprintBytes: UInt64, startAbsTime: UInt64? = nil) {
        self.pid = pid
        self.path = path
        self.footprintBytes = footprintBytes
        self.startAbsTime = startAbsTime
    }
}

/// Processes grouped by app, with their combined footprint.
public struct AppGroup: Codable, Sendable, Equatable, Identifiable {
    /// Stable identity: the outermost `.app` bundle path, or the executable name for processes outside a bundle.
    public var key: String
    public var name: String
    /// The outermost `.app` bundle path, when the group is an app.
    public var bundlePath: String?
    public var footprintBytes: UInt64
    public var processCount: Int
    /// The pid with the largest footprint, for display or opening in an activity monitor.
    public var largestPID: Int32

    public var id: String { key }
    public var isApp: Bool { bundlePath != nil }

    public init(
        key: String, name: String, bundlePath: String?, footprintBytes: UInt64, processCount: Int,
        largestPID: Int32
    ) {
        self.key = key
        self.name = name
        self.bundlePath = bundlePath
        self.footprintBytes = footprintBytes
        self.processCount = processCount
        self.largestPID = largestPID
    }
}

/// The top app groups at one moment.
public struct AppSample: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var groups: [AppGroup]
    /// Processes that could not be read (other users and root).
    public var skippedProcesses: Int

    public init(time: TimeInterval, groups: [AppGroup], skippedProcesses: Int = 0) {
        self.time = time
        self.groups = groups
        self.skippedProcesses = skippedProcesses
    }
}

/// Free space on the watched volume at one moment.
public struct DiskSample: Codable, Sendable, Equatable {
    public var time: TimeInterval
    /// Free right now (statfs). Forecasts and alerts use this.
    public var availableBytes: UInt64
    /// What Finder shows, including purgeable space macOS can free.
    public var importantAvailableBytes: UInt64
    public var totalBytes: UInt64

    public init(time: TimeInterval, availableBytes: UInt64, importantAvailableBytes: UInt64, totalBytes: UInt64) {
        self.time = time
        self.availableBytes = availableBytes
        self.importantAvailableBytes = importantAvailableBytes
        self.totalBytes = totalBytes
    }

    public var purgeableBytes: UInt64 {
        importantAvailableBytes > availableBytes ? importantAvailableBytes - availableBytes : 0
    }

    public var availableFraction: Double {
        totalBytes > 0 ? Double(availableBytes) / Double(totalBytes) : 0
    }
}
