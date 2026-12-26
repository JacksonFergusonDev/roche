import Foundation

/// Every tunable threshold, with SPEC.md's defaults. Stored by the app as JSON in user defaults.
public struct RocheSettings: Codable, Sendable, Equatable {
    public var thrashing = ThrashingThresholds()
    public var disk = DiskThresholds()
    /// Directories sized hourly whether or not FSEvents reports activity. `~` expands to the home folder;
    /// a `*` component matches any single directory name.
    public var watchlist: [String] = RocheSettings.defaultWatchlist
    /// The activity monitor app opened when the top memory user can't be quit gracefully.
    public var activityMonitorBundleID = "com.neohtop.dev"
    public var snoozeDuration: TimeInterval = 3600

    public init() {}

    public static let fallbackActivityMonitorBundleID = "com.apple.ActivityMonitor"

    static let previousDefaultWatchlist = [
        "~/Library/Caches",
        "~/Library/Developer/Xcode/DerivedData",
        "~/Library/Developer/CoreSimulator",
        "~/Library/Containers/com.docker.docker",
        "~/Library/Application Support/MobileSync/Backup",
        "~/Downloads",
        "~/.Trash",
        "~/Library/Containers/*/Data/Library/Caches",
        "brew:cache",
        "~/.cache",
        "~/Library/Caches/pnpm",
        "~/.npm",
        "~/.cargo/registry",
        "~/Library/Caches/uv",
    ]

    public static let defaultWatchlist =
        previousDefaultWatchlist + [
            CacheCatalog.orbStack,
            "~/.cache/uv",
            "~/.cache/prek",
            "~/Library/pnpm/store",
            "~/Library/Caches/ms-playwright",
        ]

    /// Decodes settings, filling any field missing from older saved settings with its default.
    public static func decode(_ data: Data) -> RocheSettings {
        ((try? JSONDecoder().decode(RocheSettings.self, from: data)) ?? RocheSettings()).sanitized()
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = RocheSettings()
        thrashing = (try? container.decode(ThrashingThresholds.self, forKey: .thrashing)) ?? defaults.thrashing
        disk = (try? container.decode(DiskThresholds.self, forKey: .disk)) ?? defaults.disk
        watchlist = (try? container.decode([String].self, forKey: .watchlist)) ?? defaults.watchlist
        if watchlist == Self.previousDefaultWatchlist { watchlist = Self.defaultWatchlist }
        activityMonitorBundleID =
            (try? container.decode(String.self, forKey: .activityMonitorBundleID)) ?? defaults.activityMonitorBundleID
        snoozeDuration = (try? container.decode(TimeInterval.self, forKey: .snoozeDuration)) ?? defaults.snoozeDuration
    }
}

public struct ThrashingThresholds: Codable, Sendable, Equatable {
    /// Combined swap-in and swap-out traffic, bytes per second, averaged over `window`.
    /// SPEC.md started at 20 MB/s; see engineering/decisions/thresholds.md for why the default is 40.
    public var swapRate: Double = 40 * 1024 * 1024
    public var window: TimeInterval = 45
    /// Critical pressure held this long counts as thrashing whatever the swap rate.
    public var criticalDuration: TimeInterval = 30
    /// Calm conditions must hold this long to end an episode.
    public var exitDuration: TimeInterval = 180
    /// Swap traffic must stay below this fraction of `swapRate` to count as calm. Half, not a quarter: after a real
    /// episode, single bursts lifted the 45-second average to 13 MB/s (see engineering/decisions/thresholds.md).
    public var exitFraction: Double = 0.5
    /// Re-notify when an episode lasts this long after the last notification.
    public var renotifyAfter: TimeInterval = 15 * 60
    /// Minimum gap before re-notifying because the top app changed, so two close apps don't ping-pong.
    public var offenderChangeGap: TimeInterval = 5 * 60
    /// Calm conditions must hold this long before `elevated` drops back to `calm`, so the menu icon doesn't flicker.
    public var elevatedHold: TimeInterval = 60

    public init() {}
}

public struct DiskThresholds: Codable, Sendable, Equatable {
    /// Alert when time to full is under this and free space is under `forecastFreeFraction` of the disk.
    public var forecastHorizon: TimeInterval = 2 * 3600
    public var forecastFreeFraction: Double = 0.25
    /// Alert when time to full is under this, whatever the free fraction.
    public var urgentHorizon: TimeInterval = 20 * 60
    /// The fixed floor: the larger of these two.
    public var floorBytes: UInt64 = 10_000_000_000
    public var floorFraction: Double = 0.05
    /// Free space must be above the floor and not falling this long to clear an alert.
    public var clearDuration: TimeInterval = 30 * 60
    /// Minimum gap between repeat notifications for the same reason (time to full halving, a lower floor).
    /// Escalating to a stronger reason always notifies.
    public var renotifyGap: TimeInterval = 5 * 60
    /// Time to full halving is only worth repeating once it's under this.
    public var halvedHorizon: TimeInterval = 3600
    /// Free space at or above this multiple of the floor for `floorRecoveryDuration` rearms the floor warning, even if
    /// a slight falling trend keeps the episode open. See engineering/decisions/backtest.md.
    public var floorRecoveryFraction: Double = 1.25
    public var floorRecoveryDuration: TimeInterval = 30 * 60
    public var criticalMaximumBytes: UInt64 = 5_000_000_000
    public var criticalFloorFraction: Double = 0.2
    public var criticalRecoveryFraction: Double = 1.25
    public var criticalRecoveryDuration: TimeInterval = 5 * 60
    public var criticalReminderInterval: TimeInterval = 4 * 3600

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        forecastHorizon = try values.decodeIfPresent(Double.self, forKey: .forecastHorizon) ?? forecastHorizon
        forecastFreeFraction =
            try values.decodeIfPresent(Double.self, forKey: .forecastFreeFraction) ?? forecastFreeFraction
        urgentHorizon = try values.decodeIfPresent(Double.self, forKey: .urgentHorizon) ?? urgentHorizon
        floorBytes = try values.decodeIfPresent(UInt64.self, forKey: .floorBytes) ?? floorBytes
        floorFraction = try values.decodeIfPresent(Double.self, forKey: .floorFraction) ?? floorFraction
        clearDuration = try values.decodeIfPresent(Double.self, forKey: .clearDuration) ?? clearDuration
        renotifyGap = try values.decodeIfPresent(Double.self, forKey: .renotifyGap) ?? renotifyGap
        halvedHorizon = try values.decodeIfPresent(Double.self, forKey: .halvedHorizon) ?? halvedHorizon
        floorRecoveryFraction =
            try values.decodeIfPresent(Double.self, forKey: .floorRecoveryFraction) ?? floorRecoveryFraction
        floorRecoveryDuration =
            try values.decodeIfPresent(Double.self, forKey: .floorRecoveryDuration) ?? floorRecoveryDuration
        criticalMaximumBytes =
            try values.decodeIfPresent(UInt64.self, forKey: .criticalMaximumBytes) ?? criticalMaximumBytes
        criticalFloorFraction =
            try values.decodeIfPresent(Double.self, forKey: .criticalFloorFraction) ?? criticalFloorFraction
        criticalRecoveryFraction =
            try values.decodeIfPresent(Double.self, forKey: .criticalRecoveryFraction) ?? criticalRecoveryFraction
        criticalRecoveryDuration =
            try values.decodeIfPresent(Double.self, forKey: .criticalRecoveryDuration) ?? criticalRecoveryDuration
        criticalReminderInterval =
            try values.decodeIfPresent(Double.self, forKey: .criticalReminderInterval) ?? criticalReminderInterval
    }

    public func floor(totalBytes: UInt64) -> UInt64 {
        max(floorBytes, UInt64(Double(totalBytes) * floorFraction))
    }

    func criticalFloor(totalBytes: UInt64) -> UInt64 {
        min(criticalMaximumBytes, UInt64(Double(floor(totalBytes: totalBytes)) * criticalFloorFraction))
    }

    func isCritical(availableBytes: UInt64, totalBytes: UInt64) -> Bool {
        let floor = criticalFloor(totalBytes: totalBytes)
        return floor > 0 && availableBytes <= floor
    }
}
