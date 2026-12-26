import Foundation

/// Critical warnings rearm independently of the ordinary disk episode and its forecast.
struct CriticalDiskNotice: Sendable {
    private(set) var memory: MonitorEngine.CriticalDiskMemory?
    private var awaitingResult = false
    private var recovery = SustainedRecovery()

    mutating func restore(_ memory: MonitorEngine.CriticalDiskMemory, now: TimeInterval) {
        let age = now - memory.attemptedAt
        if age >= 0 && age < 86_400 { self.memory = memory }
    }

    mutating func observeRecovery(_ sample: DiskSample, thresholds: DiskThresholds) {
        guard memory != nil else {
            recovery = SustainedRecovery()
            return
        }
        let floor = thresholds.criticalFloor(totalBytes: sample.totalBytes)
        let level = Double(floor) * thresholds.criticalRecoveryFraction
        if recovery.observe(sample, atLeast: level, for: thresholds.criticalRecoveryDuration) {
            self = CriticalDiskNotice()
        }
    }

    /// Returns whether a due attempt is a retry. Retries share the history entry for the original warning.
    mutating func begin(at now: TimeInterval, thresholds: DiskThresholds) -> Bool? {
        guard !awaitingResult else { return nil }
        if let memory {
            let interval = memory.accepted ? thresholds.criticalReminderInterval : thresholds.renotifyGap
            guard now - memory.attemptedAt >= interval else { return nil }
        }
        let retry = memory?.accepted == false
        memory = .init(attemptedAt: now, accepted: false)
        awaitingResult = true
        return retry
    }

    mutating func complete(at time: TimeInterval, accepted: Bool) {
        guard memory?.attemptedAt == time, awaitingResult else { return }
        memory?.accepted = accepted
        awaitingResult = false
    }
}
