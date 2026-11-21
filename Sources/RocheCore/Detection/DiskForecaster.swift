import Foundation

/// Where free space is heading.
public struct DiskForecast: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var availableBytes: UInt64
    public var totalBytes: UInt64
    /// Theil-Sen slope over the long window, bytes per second (negative when falling).
    public var longSlope: Double?
    /// Theil-Sen slope over the short window, bytes per second.
    public var shortSlope: Double?

    public init(
        time: TimeInterval, availableBytes: UInt64, totalBytes: UInt64, longSlope: Double?, shortSlope: Double?
    ) {
        self.time = time
        self.availableBytes = availableBytes
        self.totalBytes = totalBytes
        self.longSlope = longSlope
        self.shortSlope = shortSlope
    }

    /// The faster of the two falling rates, in bytes per second, or nil when free space isn't falling.
    public var fallingRate: Double? {
        let rates = [longSlope, shortSlope].compactMap { $0 }.filter { $0 < 0 }.map { -$0 }
        return rates.max()
    }

    /// Seconds until free space reaches zero at the falling rate.
    public var timeToFull: TimeInterval? {
        guard let rate = fallingRate, rate > 0 else { return nil }
        return Double(availableBytes) / rate
    }

    public var availableFraction: Double { totalBytes > 0 ? Double(availableBytes) / Double(totalBytes) : 0 }
}

/// Fits free space against time with Theil-Sen (the median of pairwise slopes), so one large deletion or copy
/// doesn't dominate the trend.
public struct DiskForecaster: Sendable {
    public var longWindow: TimeInterval = 60 * 60
    public var shortWindow: TimeInterval = 10 * 60
    /// The long fit needs samples spanning at least this long, so a fresh start doesn't extrapolate from noise.
    public var longMinimumSpan: TimeInterval = 15 * 60
    /// The short fit reacts fast: two minutes of samples are enough to catch a large download.
    public var shortMinimumSpan: TimeInterval = 2 * 60
    /// Fewer points than this and a window gives no slope.
    public var minimumSamples = 3
    /// Caps the points per fit so the pairwise slope count stays small (n² / 2).
    public var maximumSamples = 120

    public init() {}

    public func forecast(_ samples: [DiskSample], now: TimeInterval) -> DiskForecast? {
        guard let latest = samples.last(where: { $0.time <= now }) else { return nil }
        return DiskForecast(
            time: latest.time,
            availableBytes: latest.availableBytes,
            totalBytes: latest.totalBytes,
            longSlope: slope(samples, window: longWindow, minimumSpan: longMinimumSpan, removeSteps: true, now: now),
            shortSlope: slope(samples, window: shortWindow, minimumSpan: shortMinimumSpan, removeSteps: false, now: now)
        )
    }

    /// A one-interval change bigger than this (and far from the typical rate) counts as a step, not a trend.
    public var stepFloor: Double = 1_000_000_000

    func slope(
        _ samples: [DiskSample], window: TimeInterval, minimumSpan: TimeInterval, removeSteps: Bool,
        now: TimeInterval
    ) -> Double? {
        var points = samples.filter { $0.time > now - window && $0.time <= now }
            .map { (x: $0.time, y: Double($0.availableBytes)) }
        guard points.count >= minimumSamples, let first = points.first, let last = points.last,
            last.x - first.x >= minimumSpan
        else { return nil }
        if removeSteps { points = Self.removingSteps(points, floor: stepFloor) }
        if points.count > maximumSamples {
            let stride = Double(points.count) / Double(maximumSamples)
            points = (0..<maximumSamples).map { points[Int(Double($0) * stride)] } + [last]
        }
        return Self.theilSen(points)
    }

    /// Removes level shifts: intervals whose change is far from the typical rate and larger than `floor` are
    /// replaced by the median rate. A single large deletion or copy then can't drag the long trend, while the short
    /// window (which keeps steps) still reacts to fast, sustained writes such as a download.
    static func removingSteps(_ points: [(x: Double, y: Double)], floor: Double) -> [(x: Double, y: Double)] {
        guard points.count >= 3 else { return points }
        let rates = zip(points, points.dropFirst()).map { a, b in b.x > a.x ? (b.y - a.y) / (b.x - a.x) : 0 }
        let median = Self.median(rates)
        let spread = 1.4826 * Self.median(rates.map { abs($0 - median) })
        var result = [points[0]]
        var offset = 0.0
        for pair in zip(points, points.dropFirst()) {
            let dx = pair.1.x - pair.0.x
            let change = pair.1.y - pair.0.y
            if abs(change - median * dx) > max(floor, 6 * spread * dx) {
                offset += median * dx - change
            }
            result.append((pair.1.x, pair.1.y + offset))
        }
        return result
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// The median of the slopes between every pair of points with distinct x.
    static func theilSen(_ points: [(x: Double, y: Double)]) -> Double? {
        var slopes: [Double] = []
        slopes.reserveCapacity(points.count * (points.count - 1) / 2)
        for i in points.indices {
            for j in points.indices where j > i {
                let dx = points[j].x - points[i].x
                if dx != 0 { slopes.append((points[j].y - points[i].y) / dx) }
            }
        }
        guard !slopes.isEmpty else { return nil }
        slopes.sort()
        let middle = slopes.count / 2
        return slopes.count.isMultiple(of: 2) ? (slopes[middle - 1] + slopes[middle]) / 2 : slopes[middle]
    }
}
