import Darwin
import Foundation

/// Reads free space on the volume that holds the user's home folder (the data volume on a standard install).
public struct VolumeDiskSampler: DiskSampler {
    public let url: URL
    private let clock: any WallClock

    public init(url: URL = FileManager.default.homeDirectoryForCurrentUser, clock: any WallClock = SystemClock()) {
        self.url = url
        self.clock = clock
    }

    public func read() throws -> DiskSample {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else {
            throw SamplingError("statfs \(url.path) failed: \(String(cString: strerror(errno)))")
        }
        let blockSize = UInt64(fs.f_bsize)
        let available = UInt64(fs.f_bavail) &* blockSize
        let total = UInt64(fs.f_blocks) &* blockSize

        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey,
        ])
        let important = values?.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) } ?? available
        let totalCapacity = values?.volumeTotalCapacity.map { UInt64(max(0, $0)) } ?? total
        return DiskSample(
            time: clock.now().timeIntervalSince1970,
            availableBytes: available,
            importantAvailableBytes: important,
            totalBytes: totalCapacity > 0 ? totalCapacity : total
        )
    }
}
