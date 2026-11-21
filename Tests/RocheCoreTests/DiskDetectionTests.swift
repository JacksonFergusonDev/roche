import Foundation
import Testing

@testable import RocheCore

@Suite struct DiskForecasterTests {
    func samples(minutes: Int, start: Double, perMinute: Double, total: Double = 500 * GB) -> [DiskSample] {
        (0..<minutes).map {
            let free = UInt64(start + perMinute * Double($0))
            return DiskSample(
                time: Double($0 * 60), availableBytes: free, importantAvailableBytes: free, totalBytes: UInt64(total))
        }
    }

    @Test func steadyFallGivesTimeToFull() throws {
        let data = samples(minutes: 60, start: 100 * GB, perMinute: -0.5 * GB)
        let forecast = try #require(DiskForecaster().forecast(data, now: 59 * 60))
        let rate = try #require(forecast.fallingRate)
        #expect(abs(rate - 0.5 * GB / 60) < 1)
        #expect(abs(try #require(forecast.timeToFull) - Double(forecast.availableBytes) / rate) < 1)
    }

    @Test func risingOrFlatSpaceHasNoTimeToFull() throws {
        let rising = try #require(
            DiskForecaster().forecast(samples(minutes: 30, start: 10 * GB, perMinute: GB), now: 29 * 60))
        #expect(rising.fallingRate == nil)
        #expect(rising.timeToFull == nil)
    }

    @Test func tooLittleHistoryGivesNoSlope() throws {
        let forecast = try #require(
            DiskForecaster().forecast(samples(minutes: 2, start: 10 * GB, perMinute: -GB), now: 60))
        #expect(forecast.longSlope == nil)
        #expect(forecast.shortSlope == nil)
    }

    @Test func stepRemovalKeepsTheTrendAcrossAJump() {
        var points = (0..<20).map { (x: Double($0 * 60), y: 100 * GB - Double($0) * 0.1 * GB) }
        for i in 10..<20 { points[i].y += 40 * GB }
        let cleaned = DiskForecaster.removingSteps(points, floor: GB)
        let slope = DiskForecaster.theilSen(cleaned) ?? 0
        #expect(abs(slope - (-0.1 * GB / 60)) < 1)
    }

    @Test func theilSenIgnoresAnOutlier() {
        var points = (0..<10).map { (x: Double($0), y: Double(100 - $0)) }
        points[5].y = 10_000
        #expect(DiskForecaster.theilSen(points) == -1)
    }

    @Test func usesTheFasterOfTheTwoRates() {
        let forecast = DiskForecast(time: 0, availableBytes: 100, totalBytes: 1000, longSlope: -1, shortSlope: -4)
        #expect(forecast.fallingRate == 4)
        #expect(forecast.timeToFull == 25)
        let mixed = DiskForecast(time: 0, availableBytes: 100, totalBytes: 1000, longSlope: -2, shortSlope: 3)
        #expect(mixed.fallingRate == 2)
    }

    @Test func deletionDuringFillDoesNotPanicTheForecast() throws {
        let disk = Fixtures.disk(try Fixtures.load("disk-deletion-during-fill"))
        let forecaster = DiskForecaster()
        let trueRate = 10 * GB / 3600
        // Through and after the 40 GB deletion at 90 minutes, the long trend stays near the true fill rate and
        // never says space is rising fast or falling wildly.
        for sample in disk where sample.time >= disk[0].time + 20 * 60 {
            let forecast = try #require(forecaster.forecast(disk, now: sample.time))
            let long = try #require(forecast.longSlope)
            #expect(long < 0, "long slope rose at \(sample.time - disk[0].time)")
            #expect(-long < trueRate * 2.5)
            if let full = forecast.timeToFull { #expect(full > 3 * 3600) }
        }
        #expect(Replay.run(try Fixtures.load("disk-deletion-during-fill")).events.isEmpty)
    }
}

@Suite struct DiskDetectorTests {
    func forecast(_ time: Double, free: Double, total: Double = 500 * GB, slope: Double?) -> DiskForecast {
        DiskForecast(
            time: time, availableBytes: UInt64(free), totalBytes: UInt64(total), longSlope: slope, shortSlope: nil)
    }

    @Test func reasons() {
        let detector = DiskDetector()
        // 2 hours left but 40% free: no forecast alert.
        #expect(detector.reasons(for: forecast(0, free: 200 * GB, slope: -200 * GB / 7000)).isEmpty)
        // Under 2 hours and under 25% free.
        #expect(detector.reasons(for: forecast(0, free: 100 * GB, slope: -100 * GB / 7000)) == [.forecast])
        // Under 20 minutes whatever the percentage.
        #expect(detector.reasons(for: forecast(0, free: 300 * GB, slope: -300 * GB / 1000)) == [.urgent])
        // The floor is the larger of 10 GB and 5%: 25 GB on 500 GB.
        #expect(detector.reasons(for: forecast(0, free: 24 * GB, slope: nil)) == [.floor])
        #expect(detector.reasons(for: forecast(0, free: 9 * GB, total: 100 * GB, slope: nil)) == [.floor])
        #expect(detector.reasons(for: forecast(0, free: 11 * GB, total: 100 * GB, slope: nil)).isEmpty)
    }

    @Test func clearsAfterThirtyMinutesAboveTheFloorAndNotFalling() {
        var detector = DiskDetector()
        #expect(detector.ingest(forecast(0, free: 20 * GB, slope: nil)) == .raised(.floor))
        #expect(detector.ingest(forecast(60, free: 100 * GB, slope: nil)) == nil)
        #expect(detector.ingest(forecast(60 + 29 * 60, free: 100 * GB, slope: nil)) == nil)
        // Falling resets the clear timer.
        #expect(detector.ingest(forecast(60 + 29 * 60 + 30, free: 100 * GB, slope: -1)) == nil)
        #expect(detector.ingest(forecast(60 + 50 * 60, free: 100 * GB, slope: nil)) == nil)
        #expect(detector.ingest(forecast(60 + 81 * 60, free: 100 * GB, slope: nil)) == .cleared)
        #expect(detector.state == .ok)
    }

    @Test func escalatesFromForecastToUrgent() {
        var detector = DiskDetector()
        #expect(detector.ingest(forecast(0, free: 100 * GB, slope: -100 * GB / 7000)) == .raised(.forecast))
        #expect(detector.ingest(forecast(60, free: 90 * GB, slope: -90 * GB / 600)) == .escalated(.urgent))
    }
}

@Suite struct DiskFixtureTests {
    @Test func slowFillWarnsAboutTwoHoursAheadAndNamesCoreSimulator() throws {
        let result = Replay.run(try Fixtures.load("disk-slow-fill"))
        let first = try #require(result.events.first)
        guard case .disk(let alert) = first.alert else {
            Issue.record("expected a disk alert")
            return
        }
        #expect(alert.reason == .forecast)
        #expect(first.offset >= 55 * 60 && first.offset <= 65 * 60)
        #expect(first.message.title == "Your disk will be full in about 2 hours")
        #expect(first.message.actionTitles.first == "Reveal CoreSimulator")
        #expect(first.message.body.contains("Most of it: CoreSimulator +"))
        // Later notifications come from escalation, halving or a lower floor, never more often than every 5 minutes
        // for the same reason.
        #expect(result.events.count <= 7)
        for (a, b) in zip(result.events, result.events.dropFirst()) {
            #expect(b.offset - a.offset >= 60)
        }
    }

    @Test func downloadSpikeAlertsWithinMinutes() throws {
        let result = Replay.run(try Fixtures.load("disk-download-spike"))
        // The download starts at 60:00 on a disk with 30% free.
        let urgent = result.events.first {
            if case .disk(let alert) = $0.alert { alert.reason == .urgent } else { false }
        }
        let event = try #require(urgent)
        #expect(event.offset <= 65 * 60)
        #expect(event.message.title.hasPrefix("Your disk will be full in about"))
        #expect(event.message.actionTitles.first == "Reveal Downloads")
        #expect(result.events.count <= 4)
    }
}
