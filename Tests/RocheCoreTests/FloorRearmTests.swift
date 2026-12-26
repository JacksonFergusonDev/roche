import Foundation
import Testing

@testable import RocheCore

/// The floor on this 500 GB disk is 25 GB, so its warning rearms at 31.25 GB. Free space above the floor keeps falling
/// slightly, which is what kept a real episode open for 13 days.
@Suite struct FloorRearmTests {
    private var engine = MonitorEngine()

    private func sample(_ minute: Int, _ freeGB: Double) -> DiskSample {
        let free = UInt64(freeGB * GB)
        return DiskSample(
            time: Double(minute * 60), availableBytes: free, importantAvailableBytes: free,
            totalBytes: UInt64(500 * GB))
    }

    private func reasons(_ alerts: [Alert]) -> [DiskAlertReason] {
        alerts.compactMap { if case .disk(let alert) = $0 { alert.reason } else { nil } }
    }

    /// Feeds minutes of nearly steady space and returns the reasons of any alerts.
    private mutating func hold(_ minutes: ClosedRange<Int>, _ freeGB: Double) -> [DiskAlertReason] {
        minutes.flatMap { reasons(engine.ingest(sample($0, freeGB - Double($0) * 0.001))) }
    }

    /// Falls from 60 GB by 3.6 GB an hour, too slowly for the forecast to say anything, through minute `last`.
    private mutating func drift(from first: Int, through last: Int) -> [DiskAlertReason] {
        (first...last).flatMap { reasons(engine.ingest(sample($0, 60 - Double($0 - first) * 0.06))) }
    }

    @Test mutating func aSecondFallBelowTheFloorWarnsAgainWhileTheEpisodeIsOpen() {
        #expect(hold(0...5, 20) == [.floor])
        #expect(hold(6...80, 60).isEmpty)
        // It reaches the floor after 583 minutes, nowhere near half of the last warning's free space.
        // Once per fall: the hour after that says nothing more.
        #expect(drift(from: 81, through: 81 + 640) == [.floor])
        #expect(engine.disk.state == .alert)
    }

    @Test mutating func aShortOrShallowRecoveryDoesNotRearm() {
        #expect(hold(0...5, 20) == [.floor])
        // Above the floor for an hour, but under 125% of it.
        #expect(hold(6...66, 30).isEmpty)
        #expect(engine.diskMemory?.floorRearmed == nil)
        // High enough, but only for 29 minutes.
        #expect(hold(67...96, 40).isEmpty)
        #expect(engine.diskMemory?.floorRearmed == nil)
    }

    @Test mutating func sleepIsNotRecovery() {
        #expect(hold(0...5, 20) == [.floor])
        #expect(hold(6...16, 40).isEmpty)
        #expect(hold(600...620, 40).isEmpty)
        #expect(engine.diskMemory?.floorRearmed == nil)
    }

    @Test mutating func aRearmedWarningSurvivesARestart() throws {
        #expect(hold(0...5, 20) == [.floor])
        #expect(hold(6...40, 60).isEmpty)
        let saved = try JSONEncoder().encode(try #require(engine.diskMemory))
        engine = MonitorEngine()
        engine.restore(try JSONDecoder().decode(MonitorEngine.DiskMemory.self, from: saved), now: 41 * 60)
        #expect(reasons(engine.ingest(sample(41, 24))) == [.floor])
    }

    @Test mutating func aNoticeFromAnOlderVersionStillDecodes() throws {
        let legacy = Data(#"{"time":0,"reason":"floor","available":21474836480}"#.utf8)
        engine.restore(try JSONDecoder().decode(MonitorEngine.DiskMemory.self, from: legacy), now: 60)
        #expect(reasons(engine.ingest(sample(1, 24))).isEmpty)
    }

    @Test mutating func snoozeHoldsARearmedWarningUntilItEnds() {
        #expect(hold(0...5, 20) == [.floor])
        #expect(hold(6...80, 60).isEmpty)
        engine.snooze(.disk, until: Double(81 + 600) * 60)
        #expect(drift(from: 81, through: 81 + 599).isEmpty)
        #expect(reasons(engine.ingest(sample(81 + 600, 24))) == [.floor])
    }
}
