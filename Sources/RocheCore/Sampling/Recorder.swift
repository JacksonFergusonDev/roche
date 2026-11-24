import Foundation

/// Decides which samples are due at each 5-second memory tick, following SPEC.md's schedule:
/// memory every 5 s, app groups every 60 s (every 10 s while pressure is warning or critical) and disk every 60 s.
public struct SamplingSchedule: Sendable, Equatable {
    public var memoryInterval: TimeInterval = 5
    public var appInterval: TimeInterval = 60
    public var appIntervalUnderPressure: TimeInterval = 10
    public var diskInterval: TimeInterval = 60
    /// The shortest gap between an on-demand app sample (an app quit, the menu opened) and the previous one.
    public var minimumAppRefresh: TimeInterval = 3

    public init() {}

    public func appsDue(now: TimeInterval, last: TimeInterval?, pressure: PressureLevel) -> Bool {
        guard let last else { return true }
        let interval = pressure >= .warning ? appIntervalUnderPressure : appInterval
        // Allow a little slack so timer leeway doesn't push a sample to the next tick.
        return now - last >= interval - 1
    }

    public func diskDue(now: TimeInterval, last: TimeInterval?) -> Bool {
        guard let last else { return true }
        return now - last >= diskInterval - 1
    }
}
