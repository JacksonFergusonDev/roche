import Foundation

public enum ThrashingState: String, Codable, Sendable, Comparable {
    case calm
    case elevated
    case thrashing

    private var rank: Int {
        switch self {
        case .calm: 0
        case .elevated: 1
        case .thrashing: 2
        }
    }

    public static func < (lhs: ThrashingState, rhs: ThrashingState) -> Bool { lhs.rank < rhs.rank }
}

/// What memory looks like right now, for the menu and the menu bar icon. Notifications follow `ThrashingState`, which
/// holds an episode open through a few quiet minutes; this follows the last few samples so the menu reacts at once.
public enum MemoryStatus: String, Codable, Sendable {
    case calm
    case elevated
    /// An episode is still open for notifications, but swapping has already eased.
    case recovering
    case thrashing
}

/// A state machine over memory samples with hysteresis, so it doesn't flap.
///
/// - Enters `thrashing` when, over the sliding window, pressure stayed at least warning and swap traffic averaged at
///   least the threshold, or when pressure has been critical for `criticalDuration`.
/// - Leaves `thrashing` once pressure is below critical and swap traffic has stayed under a quarter of the threshold
///   for `exitDuration`. See engineering/decisions/thresholds.md for why warning pressure is allowed here.
/// - `elevated` means pressure is at least warning, or swap traffic is above the calm level, without thrashing.
public struct ThrashingDetector: Sendable {
    public var thresholds: ThrashingThresholds
    public private(set) var state: ThrashingState = .calm
    /// When the current episode started, while thrashing.
    public private(set) var episodeStart: TimeInterval?

    private var window: [MemorySample] = []
    private var criticalSince: TimeInterval?
    private var calmSince: TimeInterval?
    private var settledSince: TimeInterval?
    /// A gap longer than this (sleep, a stopped app) resets the window.
    public var maximumGap: TimeInterval = 30

    public init(thresholds: ThrashingThresholds = ThrashingThresholds()) {
        self.thresholds = thresholds
    }

    public enum Transition: Equatable, Sendable {
        case started(at: TimeInterval)
        case ended(at: TimeInterval, duration: TimeInterval)
    }

    /// The window's average swap traffic, bytes per second.
    public var averageSwapRate: Double {
        window.isEmpty ? 0 : window.map(\.swapRate).reduce(0, +) / Double(window.count)
    }

    @discardableResult
    public mutating func ingest(_ sample: MemorySample) -> Transition? {
        if let last = window.last {
            guard sample.time > last.time else { return nil }
            if sample.time - last.time > maximumGap {
                window.removeAll()
                criticalSince = nil
                calmSince = nil
            }
        }
        window.append(sample)
        window.removeAll { $0.time <= sample.time - thresholds.window }

        if sample.pressure == .critical {
            criticalSince = criticalSince ?? sample.time
        } else {
            criticalSince = nil
        }

        let average = averageSwapRate
        let covered = (window.last?.time ?? 0) - (window.first?.time ?? 0) >= thresholds.window * 0.75
        let sustainedSwap =
            covered && average >= thresholds.swapRate && window.allSatisfy { $0.pressure >= .warning }
        let sustainedCritical = criticalSince.map { sample.time - $0 >= thresholds.criticalDuration } ?? false
        let quiet = sample.pressure < .critical && average < thresholds.swapRate * thresholds.exitFraction

        switch state {
        case .thrashing:
            if quiet {
                calmSince = calmSince ?? sample.time
            } else {
                calmSince = nil
            }
            if let since = calmSince, sample.time - since >= thresholds.exitDuration {
                let start = episodeStart ?? since
                state = baseline(sample, average: average)
                episodeStart = nil
                calmSince = nil
                return .ended(at: sample.time, duration: sample.time - start)
            }
            return nil
        case .calm, .elevated:
            if sustainedSwap || sustainedCritical {
                state = .thrashing
                episodeStart = sample.time
                calmSince = nil
                settledSince = nil
                return .started(at: sample.time)
            }
            state = baseline(sample, average: average)
            return nil
        }
    }

    /// `elevated` while pressure is up or swap traffic is above the calm level; back to `calm` only after
    /// `elevatedHold` of calm conditions.
    private mutating func baseline(_ sample: MemorySample, average: Double) -> ThrashingState {
        let raised = sample.pressure >= .warning || average >= thresholds.swapRate * thresholds.exitFraction
        if raised {
            settledSince = nil
            return .elevated
        }
        if state == .calm { return .calm }
        settledSince = settledSince ?? sample.time
        if let since = settledSince, sample.time - since >= thresholds.elevatedHold {
            settledSince = nil
            return .calm
        }
        return .elevated
    }

    /// How far back `status` looks: three samples at the normal 5-second cadence, enough to smooth one burst.
    public static let statusWindow: TimeInterval = 15

    /// Swap traffic over the last `statusWindow`, bytes per second. `status` uses it, and the menu shows it next to
    /// the status so the two always agree.
    public var recentSwapRate: Double {
        guard let last = window.last else { return 0 }
        let recent = window.filter { $0.time > last.time - Self.statusWindow }
        return recent.map(\.swapRate).reduce(0, +) / Double(recent.count)
    }

    /// The pressure in the latest sample, which `status` uses.
    public var latestPressure: PressureLevel { window.last?.pressure ?? .normal }

    /// The live view of memory, without the exit and calm holds that keep notifications from flapping.
    public var status: MemoryStatus {
        guard !window.isEmpty else { return state == .thrashing ? .thrashing : .calm }
        let rate = recentSwapRate
        let heavy = latestPressure == .critical || rate >= thresholds.swapRate
        if state == .thrashing { return heavy ? .thrashing : .recovering }
        let raised = latestPressure >= .warning || rate >= thresholds.swapRate * thresholds.exitFraction
        return raised ? .elevated : .calm
    }
}

extension MemoryStatus {
    /// The one line that describes memory, for the menu headline and the menu bar icon. `pressure` must be the
    /// reading `status` came from, so the line never contradicts the pressure shown beside it.
    public func headline(pressure: PressureLevel) -> String {
        switch self {
        case .thrashing: "Swapping heavily"
        case .recovering: "Recovering from heavy swapping"
        case .elevated:
            switch pressure {
            case .critical: "Memory pressure is critical"
            case .warning: "Memory pressure is up"
            case .normal: "Swap traffic is up"
            }
        case .calm: "Memory is fine"
        }
    }
}
