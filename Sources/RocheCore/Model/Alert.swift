import Foundation

/// An app in a thrashing alert, with how much it grew.
public struct AlertApp: Codable, Sendable, Equatable {
    public var group: AppGroup
    public var growth: AppGrowth?
    /// Where a command-line group came from, when Roche could tell. Alerts stored before this have none.
    public var origin: ProcessOrigin?

    public init(group: AppGroup, growth: AppGrowth?, origin: ProcessOrigin? = nil) {
        self.group = group
        self.growth = growth
        self.origin = origin
    }
}

public struct ThrashingAlert: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var episodeStart: TimeInterval
    public var pressure: PressureLevel
    /// Average swap traffic over the detector window, bytes per second.
    public var swapRate: Double
    public var physicalBytes: UInt64
    /// Top memory users, largest first.
    public var apps: [AlertApp]
    /// Whether the top app can be quit gracefully. When false, the alert offers the activity monitor instead.
    public var topAppQuittable: Bool
    /// True for a repeat notification within the same episode.
    public var isReminder: Bool

    public init(
        time: TimeInterval, episodeStart: TimeInterval, pressure: PressureLevel, swapRate: Double,
        physicalBytes: UInt64, apps: [AlertApp], topAppQuittable: Bool, isReminder: Bool = false
    ) {
        self.time = time
        self.episodeStart = episodeStart
        self.pressure = pressure
        self.swapRate = swapRate
        self.physicalBytes = physicalBytes
        self.apps = apps
        self.topAppQuittable = topAppQuittable
        self.isReminder = isReminder
    }

    public var topApp: AppGroup? { apps.first?.group }
}

public struct DiskAlert: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var reason: DiskAlertReason
    public var forecast: DiskForecast
    public var importantAvailableBytes: UInt64?
    public var growth: GrowthReport?
    /// Local APFS snapshots at the last count, when known.
    public var snapshotCount: Int?
    /// A retry submits the current warning again without adding another entry to alert history.
    public var retryingNotification: Bool? = nil

    public init(
        time: TimeInterval, reason: DiskAlertReason, forecast: DiskForecast, importantAvailableBytes: UInt64? = nil,
        growth: GrowthReport? = nil, snapshotCount: Int? = nil
    ) {
        self.time = time
        self.reason = reason
        self.forecast = forecast
        self.importantAvailableBytes = importantAvailableBytes
        self.growth = growth
        self.snapshotCount = snapshotCount
    }

    public var topBucket: BucketGrowth? { growth?.meaningful.first }
}

public enum AlertKind: String, Codable, Sendable, CaseIterable {
    case thrashing
    case disk
}

public enum Alert: Codable, Sendable, Equatable {
    case thrashing(ThrashingAlert)
    case disk(DiskAlert)

    public var kind: AlertKind {
        switch self {
        case .thrashing: .thrashing
        case .disk: .disk
        }
    }

    public var time: TimeInterval {
        switch self {
        case .thrashing(let alert): alert.time
        case .disk(let alert): alert.time
        }
    }
}

extension Alert {
    /// The same alert as if raised at `time`, for alerts replayed from a fixture into the running app.
    public func restamped(to time: TimeInterval) -> Alert {
        switch self {
        case .thrashing(var alert):
            let elapsed = alert.time - alert.episodeStart
            alert.time = time
            alert.episodeStart = time - elapsed
            return .thrashing(alert)
        case .disk(var alert):
            alert.time = time
            alert.forecast.time = time
            return .disk(alert)
        }
    }
}
