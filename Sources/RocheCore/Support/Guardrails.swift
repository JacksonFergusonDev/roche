import Foundation

// Limits that keep Roche from becoming a problem itself, whatever its settings say or whatever bug slips past the
// detectors. See engineering/decisions/guardrails.md.

extension RocheSettings {
    /// These settings with every value pulled into a safe range. Out-of-range or non-numeric values come from hand
    /// edits or older versions; a swap threshold of zero, for one, would alert constantly.
    public func sanitized() -> RocheSettings {
        let defaults = RocheSettings()
        var s = self
        func clamp(_ value: Double, _ low: Double, _ high: Double, _ fallback: Double) -> Double {
            value.isFinite ? min(max(value, low), high) : fallback
        }
        let t = defaults.thrashing
        s.thrashing.swapRate = clamp(s.thrashing.swapRate, 1024 * 1024, 1024 * 1024 * 1024, t.swapRate)
        s.thrashing.window = clamp(s.thrashing.window, 10, 600, t.window)
        s.thrashing.criticalDuration = clamp(s.thrashing.criticalDuration, 5, 600, t.criticalDuration)
        s.thrashing.exitDuration = clamp(s.thrashing.exitDuration, 30, 3600, t.exitDuration)
        s.thrashing.exitFraction = clamp(s.thrashing.exitFraction, 0.05, 0.9, t.exitFraction)
        s.thrashing.renotifyAfter = clamp(s.thrashing.renotifyAfter, 5 * 60, 24 * 3600, t.renotifyAfter)
        s.thrashing.offenderChangeGap = clamp(s.thrashing.offenderChangeGap, 60, 3600, t.offenderChangeGap)
        s.thrashing.elevatedHold = clamp(s.thrashing.elevatedHold, 0, 600, t.elevatedHold)

        let d = defaults.disk
        s.disk.forecastHorizon = clamp(s.disk.forecastHorizon, 10 * 60, 24 * 3600, d.forecastHorizon)
        s.disk.forecastFreeFraction = clamp(s.disk.forecastFreeFraction, 0.01, 1, d.forecastFreeFraction)
        s.disk.urgentHorizon = clamp(s.disk.urgentHorizon, 60, s.disk.forecastHorizon, d.urgentHorizon)
        s.disk.floorBytes = min(s.disk.floorBytes, 200_000_000_000)
        s.disk.floorFraction = clamp(s.disk.floorFraction, 0, 0.5, d.floorFraction)
        s.disk.clearDuration = clamp(s.disk.clearDuration, 5 * 60, 6 * 3600, d.clearDuration)
        s.disk.renotifyGap = clamp(s.disk.renotifyGap, 60, 3600, d.renotifyGap)
        s.disk.criticalMaximumBytes = min(s.disk.criticalMaximumBytes, 200_000_000_000)
        s.disk.criticalFloorFraction = clamp(s.disk.criticalFloorFraction, 0, 0.5, d.criticalFloorFraction)
        s.disk.criticalRecoveryFraction = clamp(s.disk.criticalRecoveryFraction, 1.05, 2, d.criticalRecoveryFraction)
        s.disk.criticalRecoveryDuration = clamp(s.disk.criticalRecoveryDuration, 60, 3600, d.criticalRecoveryDuration)
        s.disk.criticalReminderInterval = clamp(
            s.disk.criticalReminderInterval, 3600, 24 * 3600, d.criticalReminderInterval)

        s.snoozeDuration = clamp(s.snoozeDuration, 5 * 60, 24 * 3600, defaults.snoozeDuration)
        s.watchlist = Self.saneWatchlist(s.watchlist)
        return s
    }

    /// Drops watchlist entries that can't be right: relative paths, and ones that would size the whole disk or the
    /// whole home folder every hour. Keeps at most 100.
    static func saneWatchlist(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        let kept = entries.map { $0.trimmingCharacters(in: .whitespaces) }.filter { entry in
            isValidWatchlistEntry(entry)
                && seen.insert(entry.hasSuffix("/") ? String(entry.dropLast()) : entry).inserted
        }
        return Array(kept.prefix(100))
    }

    /// Whether `entry` is a folder Roche can sensibly size every hour: absolute or under `~/`, and not the whole disk
    /// or the whole home folder.
    public static func isValidWatchlistEntry(_ entry: String) -> Bool {
        let entry = entry.trimmingCharacters(in: .whitespaces)
        guard entry == "brew:cache" || entry.hasPrefix("/") || entry.hasPrefix("~/") else { return false }
        let trimmed = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
        return !["", "/", "~", "/Users", "/System", "/System/Volumes/Data"].contains(trimmed)
    }
}

/// A hard ceiling on notifications, under the detectors' own rules: if a bug or a flapping signal gets past them,
/// you still get at most `limit` in any hour.
public struct NotificationBudget: Sendable {
    public var limit = 6
    public var window: TimeInterval = 3600
    private var sent: [TimeInterval] = []

    public init() {}

    /// Whether a notification may go out at `now`; records it when it may.
    public mutating func allow(at now: TimeInterval) -> Bool {
        sent.removeAll { $0 <= now - window || $0 > now }
        guard sent.count < limit else { return false }
        sent.append(now)
        return true
    }
}

/// Roche watching its own cost, from its CPU time and memory footprint sampled once a minute of awake time.
public struct SelfBudget: Sendable {
    public enum Decision: Equatable, Sendable {
        case ok
        /// CPU use has been high; stop optional work (folder sizing) for a while.
        case shedLoad(averageCPU: Double)
        /// Memory has grown past anything Roche should need, most likely a leak; start fresh.
        case relaunch(footprint: UInt64)
    }

    /// Average CPU over `cpuWindow` above which optional work stops. Four times the 0.5% goal, so normal variation and
    /// a first-run sizing backlog don't trip it.
    public var cpuLimit = 0.02
    public var cpuWindow: TimeInterval = 10 * 60
    /// Five times the 50 MB goal.
    public var footprintLimit: UInt64 = 250 * 1024 * 1024
    private var samples: [(uptime: TimeInterval, cpu: TimeInterval)] = []

    public init() {}

    /// Records a reading: `uptime` in awake seconds, `cpu` as total CPU seconds used so far.
    public mutating func record(uptime: TimeInterval, cpu: TimeInterval, footprint: UInt64) -> Decision {
        if footprint > footprintLimit { return .relaunch(footprint: footprint) }
        samples.append((uptime, cpu))
        samples.removeAll { $0.uptime < uptime - cpuWindow - 1 }
        guard let first = samples.first, uptime - first.uptime >= cpuWindow * 0.9 else { return .ok }
        let average = (cpu - first.cpu) / (uptime - first.uptime)
        if average > cpuLimit {
            // Start a fresh window, so one high stretch sheds load once rather than every minute.
            samples = [(uptime, cpu)]
            return .shedLoad(averageCPU: average)
        }
        return .ok
    }
}
