import Foundation
import Testing

@testable import RocheCore

@Suite struct CriticalDiskTests {
    private func sample(_ minute: Int, freeGB: Double) -> DiskSample {
        DiskSample(
            time: Double(minute * 60), availableBytes: UInt64(freeGB * 1e9), importantAvailableBytes: 53_000_000_000,
            totalBytes: 995_000_000_000)
    }

    private func criticalAlert(_ alerts: [Alert]) -> DiskAlert? {
        guard alerts.count == 1, case .disk(let alert) = alerts[0], alert.reason == .critical else { return nil }
        return alert
    }

    @Test func warnsAgainAfterTheDecemberRecoveryWithoutClearingTheOrdinaryEpisode() throws {
        let result = Replay.run(try Fixtures.load("disk-critical-recurrence"))
        #expect(result.events.map(\.offset) == [60, 120, 600])
        #expect(result.transitions.map(\.state) == ["alert"])
        let secondCritical = try #require(criticalAlert(result.events.filter { $0.offset == 600 }.map(\.alert)))
        #expect(secondCritical.forecast.availableBytes == 1_000_000_000)
        #expect(result.events.last?.message.title == "Your disk is almost full (1.0 GB left)")
    }

    @Test func warnsFromTheFirstReadingOrWhenSwapUsesTheLastFewGB() throws {
        var freshEngine = MonitorEngine()
        let fresh = try #require(criticalAlert(freshEngine.ingest(sample(0, freeGB: 5))))
        #expect(fresh.forecast.timeToFull == nil)
        #expect(freshEngine.currentDiskReasons.first == .critical)

        var engine = MonitorEngine()
        for minute in 0..<8 {
            let swap = UInt64(minute * 9) * 1_000_000_000
            _ = engine.ingest(
                MemorySample(
                    time: Double(minute * 60), pressure: .normal, swapInRate: 0, swapOutRate: 0,
                    swapUsedBytes: swap))
            let alerts = engine.ingest(sample(minute, freeGB: Double(65 - minute * 9)))
            if minute == 7 {
                let critical = try #require(criticalAlert(alerts))
                #expect(critical.forecast.availableBytes == 2_000_000_000)
                #expect(critical.forecast.timeToFull == nil)
            }
        }
    }

    @Test func shortRecoveriesAndSamplingGapsDoNotRearmButSustainedRecoveryDoes() throws {
        var engine = MonitorEngine()
        let first = try #require(engine.ingest(sample(0, freeGB: 4)).first)
        engine.completeNotification(for: first, accepted: true)
        #expect(engine.ingest(sample(1, freeGB: 6)).isEmpty)
        #expect(engine.ingest(sample(2, freeGB: 4)).isEmpty)
        #expect(engine.ingest(sample(3, freeGB: 7)).isEmpty)
        #expect(engine.ingest(sample(10, freeGB: 7)).isEmpty)
        #expect(engine.ingest(sample(11, freeGB: 4)).isEmpty)
        for minute in 12...17 { _ = engine.ingest(sample(minute, freeGB: 7)) }
        #expect(criticalAlert(engine.ingest(sample(18, freeGB: 4))) != nil)
    }

    @Test func remindsDuringAShortageAndHonorsSnooze() throws {
        var engine = MonitorEngine()
        engine.snooze(.disk, until: 3 * 60)
        #expect(engine.ingest(sample(0, freeGB: 4)).isEmpty)
        #expect(engine.ingest(sample(2, freeGB: 4)).isEmpty)
        let first = try #require(engine.ingest(sample(3, freeGB: 4)).first)
        engine.completeNotification(for: first, accepted: true)
        #expect(engine.ingest(sample(242, freeGB: 4)).isEmpty)
        engine.snooze(.disk, until: 246 * 60)
        #expect(engine.ingest(sample(243, freeGB: 4)).isEmpty)
        let reminder = try #require(criticalAlert(engine.ingest(sample(246, freeGB: 4))))
        #expect(reminder.retryingNotification == nil)
    }

    @Test func retriesAnUnacceptedWarningOnlyOnAFreshCriticalReadingAndDoesNotDuplicateHistory() throws {
        var engine = MonitorEngine()
        let first = try #require(engine.ingest(sample(0, freeGB: 4)).first)
        #expect(engine.ingest(sample(5, freeGB: 4)).isEmpty)  // The first submission is still in flight.
        engine.completeNotification(for: first, accepted: false)
        #expect(engine.ingest(sample(6, freeGB: 6)).isEmpty)
        let second = try #require(criticalAlert(engine.ingest(sample(7, freeGB: 4))))
        #expect(second.retryingNotification == true)
        engine.completeNotification(for: .disk(second), accepted: false)
        #expect(engine.ingest(sample(11, freeGB: 4)).isEmpty)
        let third = try #require(criticalAlert(engine.ingest(sample(12, freeGB: 4))))
        #expect(third.retryingNotification == true)
        engine.completeNotification(for: .disk(third), accepted: true)
        #expect(engine.ingest(sample(17, freeGB: 4)).isEmpty)
    }

    @Test func restartKeepsTheSuccessfulSubmissionAndLegacyNoticesCanWarn() throws {
        let legacyJSON = Data(#"{"time":0,"reason":"urgent","timeToFull":14,"available":117379072}"#.utf8)
        let legacy = try JSONDecoder().decode(MonitorEngine.DiskMemory.self, from: legacyJSON)
        var upgraded = MonitorEngine()
        upgraded.restore(legacy, now: 60)
        let warning = try #require(criticalAlert(upgraded.ingest(sample(1, freeGB: 1))))
        upgraded.completeNotification(for: .disk(warning), accepted: true)
        let memory = try #require(upgraded.criticalDiskMemory)
        let saved = try JSONEncoder().encode(memory)

        var restarted = MonitorEngine()
        restarted.restore(legacy, now: 120)
        restarted.restoreCriticalDisk(
            try JSONDecoder().decode(MonitorEngine.CriticalDiskMemory.self, from: saved), now: 120)
        #expect(restarted.ingest(sample(2, freeGB: 1)).isEmpty)
        #expect(criticalAlert(restarted.ingest(sample(241, freeGB: 1))) != nil)
    }

    @Test func existingSettingsRetainCustomValuesAndGetCriticalDefaults() {
        let legacyJSON = Data(
            #"{"disk":{"forecastHorizon":3600,"forecastFreeFraction":0.2,"urgentHorizon":600,"floorBytes":20000000000,"floorFraction":0.01,"clearDuration":900,"renotifyGap":180}}"#
                .utf8)
        let thresholds = RocheSettings.decode(legacyJSON).disk
        #expect(thresholds.urgentHorizon == 600)
        #expect(thresholds.renotifyGap == 180)
        #expect(thresholds.criticalFloor(totalBytes: 995_000_000_000) == 4_000_000_000)
        #expect(thresholds.criticalReminderInterval == 4 * 3600)
        #expect(thresholds.floorRecoveryFraction == 1.25)
        #expect(thresholds.floorRecoveryDuration == 30 * 60)
        #expect(thresholds.halvedHorizon == 3600)
    }
}
