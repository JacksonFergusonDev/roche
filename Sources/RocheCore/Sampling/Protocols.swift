import Foundation

/// Reads the system-wide memory signals.
public protocol MemorySampler: Sendable {
    func read() throws -> MemoryReading
}

/// Lists processes with their footprint and executable path.
public protocol ProcessSampler: Sendable {
    /// Returns readable processes and how many were skipped because they could not be read.
    func read() -> (processes: [ProcessRecord], skipped: Int)
}

/// Reads free space on a volume.
public protocol DiskSampler: Sendable {
    func read() throws -> DiskSample
}

/// The current time. Named to avoid clashing with the standard library's `Clock`.
public protocol WallClock: Sendable {
    func now() -> Date
}

public struct SystemClock: WallClock {
    public init() {}
    public func now() -> Date { Date() }
}

public struct SamplingError: Error, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}
