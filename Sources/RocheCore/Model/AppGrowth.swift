import Foundation

/// How much an app group's footprint changed against 15 and 60 minutes ago.
public struct AppGrowth: Codable, Sendable, Equatable {
    public var change15m: Int64?
    public var change60m: Int64?

    public init(change15m: Int64?, change60m: Int64?) {
        self.change15m = change15m
        self.change60m = change60m
    }

    /// Compares `current` against the history sample closest to 15 and 60 minutes before it.
    /// A reference sample must fall within `tolerance` of the target time; groups missing from it (outside the top
    /// groups then) have unknown growth.
    public static func compute(
        current: AppSample, history: [AppSample], tolerance: TimeInterval = 300
    ) -> [String: AppGrowth] {
        let reference15 = closest(to: current.time - 15 * 60, in: history, tolerance: tolerance)
        let reference60 = closest(to: current.time - 60 * 60, in: history, tolerance: tolerance)
        var result: [String: AppGrowth] = [:]
        for group in current.groups {
            func change(_ reference: AppSample?) -> Int64? {
                guard let old = reference?.groups.first(where: { $0.key == group.key }) else { return nil }
                return Int64(group.footprintBytes) - Int64(old.footprintBytes)
            }
            result[group.key] = AppGrowth(change15m: change(reference15), change60m: change(reference60))
        }
        return result
    }

    static func closest(to target: TimeInterval, in history: [AppSample], tolerance: TimeInterval) -> AppSample? {
        history
            .filter { abs($0.time - target) <= tolerance }
            .min { abs($0.time - target) < abs($1.time - target) }
    }
}

extension Format {
    /// A signed memory change ("+3.4 GB", "-512 MB").
    public static func memoryChange(_ bytes: Int64) -> String {
        (bytes < 0 ? "-" : "+") + memory(Double(bytes.magnitude))
    }
}
