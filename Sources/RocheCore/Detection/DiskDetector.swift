import Foundation

public enum DiskAlertReason: String, Codable, Sendable, Comparable {
    /// Time to full under the forecast horizon with free space under the free fraction.
    case forecast
    /// Time to full under the urgent horizon.
    case urgent
    /// Free space under the fixed floor.
    case floor
    /// Critically low raw free space, regardless of the forecast.
    case critical

    private var rank: Int {
        switch self {
        case .forecast: 0
        case .floor: 1
        case .urgent: 2
        case .critical: 3
        }
    }

    public static func < (lhs: DiskAlertReason, rhs: DiskAlertReason) -> Bool { lhs.rank < rhs.rank }
}

public enum DiskState: String, Codable, Sendable {
    case ok
    case alert
}

/// Decides when free space deserves an alert, and when it clears.
public struct DiskDetector: Sendable {
    public var thresholds: DiskThresholds
    public private(set) var state: DiskState = .ok
    /// The strongest reason that currently holds, while in alert.
    public private(set) var reason: DiskAlertReason?
    private var clearSince: TimeInterval?

    public init(thresholds: DiskThresholds = DiskThresholds()) {
        self.thresholds = thresholds
    }

    /// Restores an alert that was active before a restart, so it isn't raised (and notified) again.
    public mutating func restore(reason: DiskAlertReason) {
        state = .alert
        self.reason = reason
        clearSince = nil
    }

    /// The reasons that hold for a forecast, strongest first.
    public func reasons(for forecast: DiskForecast) -> [DiskAlertReason] {
        var reasons: [DiskAlertReason] = []
        let floor = thresholds.floor(totalBytes: forecast.totalBytes)
        if let timeToFull = forecast.timeToFull {
            if timeToFull < thresholds.urgentHorizon { reasons.append(.urgent) }
            if timeToFull < thresholds.forecastHorizon && forecast.availableFraction < thresholds.forecastFreeFraction {
                reasons.append(.forecast)
            }
        }
        if forecast.availableBytes < floor { reasons.append(.floor) }
        return reasons.sorted(by: >)
    }

    public enum Transition: Equatable, Sendable {
        case raised(DiskAlertReason)
        case escalated(DiskAlertReason)
        case cleared
    }

    @discardableResult
    public mutating func ingest(_ forecast: DiskForecast) -> Transition? {
        let current = reasons(for: forecast)
        let floor = thresholds.floor(totalBytes: forecast.totalBytes)
        switch state {
        case .ok:
            guard let strongest = current.first else { return nil }
            state = .alert
            reason = strongest
            clearSince = nil
            return .raised(strongest)
        case .alert:
            if let strongest = current.first, let previous = reason, strongest > previous {
                reason = strongest
                clearSince = nil
                return .escalated(strongest)
            }
            let clearing = forecast.availableBytes >= floor && forecast.fallingRate == nil
            if clearing {
                clearSince = clearSince ?? forecast.time
            } else {
                clearSince = nil
            }
            if let since = clearSince, forecast.time - since >= thresholds.clearDuration {
                state = .ok
                reason = nil
                clearSince = nil
                return .cleared
            }
            if let strongest = current.first { reason = strongest }
            return nil
        }
    }
}
