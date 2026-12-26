import Foundation

/// Whether free space has stayed at or above a level for a while, so a warning about it may be given again.
struct SustainedRecovery: Sendable {
    private var since: TimeInterval?
    private var lastSample: TimeInterval?

    /// Takes each disk sample in turn. Returns true once every sample for `duration` has been at or above `level`.
    mutating func observe(_ sample: DiskSample, atLeast level: Double, for duration: TimeInterval) -> Bool {
        guard Double(sample.availableBytes) >= level else {
            self = SustainedRecovery()
            return false
        }
        // A sleep or a missed stretch of samples is not evidence of sustained recovery.
        let maximumGap = 2 * SamplingSchedule().diskInterval + 10
        if lastSample.map({ sample.time - $0 > maximumGap }) ?? true { since = sample.time }
        lastSample = sample.time
        return since.map { sample.time - $0 >= duration } ?? false
    }
}
