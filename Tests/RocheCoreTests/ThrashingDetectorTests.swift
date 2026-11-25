import Foundation
import Testing

@testable import RocheCore

@Suite struct ThrashingDetectorTests {
    func feed(_ detector: inout ThrashingDetector, from start: Int, seconds: Int, pressure: PressureLevel, swap: Double)
        -> [ThrashingDetector.Transition]
    {
        stride(from: start, to: start + seconds, by: 5).compactMap {
            detector.ingest(
                MemorySample(time: Double($0), pressure: pressure, swapInRate: swap / 2, swapOutRate: swap / 2))
        }
    }

    @Test func entersAfterSustainedSwapUnderPressure() {
        var detector = ThrashingDetector()
        let transitions = feed(&detector, from: 0, seconds: 60, pressure: .warning, swap: 60 * MB)
        #expect(transitions == [.started(at: 35)])
        #expect(detector.state == .thrashing)
    }

    @Test func heavySwapAtNormalPressureIsNotThrashing() {
        var detector = ThrashingDetector()
        #expect(feed(&detector, from: 0, seconds: 120, pressure: .normal, swap: 200 * MB).isEmpty)
        #expect(detector.state == .elevated)
    }

    @Test func criticalPressureAloneEntersAfter30Seconds() {
        var detector = ThrashingDetector()
        let transitions = feed(&detector, from: 0, seconds: 60, pressure: .critical, swap: 0)
        #expect(transitions == [.started(at: 30)])
    }

    @Test func largeIdleSwapNeverAlerts() {
        var detector = ThrashingDetector()
        for t in stride(from: 0, to: 600, by: 5) {
            detector.ingest(
                MemorySample(
                    time: Double(t), pressure: .warning, swapInRate: 0, swapOutRate: 0, swapUsedBytes: 9 << 30))
        }
        #expect(detector.state == .elevated)
    }

    @Test func exitsOnlyAfterThreeQuietMinutes() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 120, pressure: .warning, swap: 60 * MB)
        // Quiet but the window average is still high for a bit, then three quiet minutes.
        let transitions = feed(&detector, from: 120, seconds: 300, pressure: .normal, swap: 0)
        guard case .ended(let at, _)? = transitions.first else {
            Issue.record("no exit")
            return
        }
        #expect(at >= 120 + 180)
        #expect(at <= 120 + 45 + 180)
        #expect(detector.state != .thrashing)
    }

    @Test func aBriefSpikeDuringRecoveryRestartsTheExitClock() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 120, pressure: .warning, swap: 60 * MB)
        _ = feed(&detector, from: 120, seconds: 150, pressure: .normal, swap: 0)
        _ = feed(&detector, from: 270, seconds: 10, pressure: .critical, swap: 0)
        #expect(feed(&detector, from: 280, seconds: 170, pressure: .normal, swap: 0).isEmpty)
        #expect(detector.state == .thrashing)
    }

    @Test func aLongGapResetsTheWindow() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 30, pressure: .warning, swap: 60 * MB)
        // The Mac slept for an hour; one heavy sample afterwards must not complete the old window.
        #expect(
            detector.ingest(MemorySample(time: 3630, pressure: .warning, swapInRate: 60 * MB, swapOutRate: 0)) == nil)
        #expect(detector.state != .thrashing)
    }

    @Test func elevatedHoldsAMinuteBeforeCalm() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 10, pressure: .warning, swap: 0)
        _ = feed(&detector, from: 10, seconds: 55, pressure: .normal, swap: 0)
        #expect(detector.state == .elevated)
        _ = feed(&detector, from: 65, seconds: 10, pressure: .normal, swap: 0)
        #expect(detector.state == .calm)
    }

    @Test func statusShowsRecoveryWithinSecondsWhileTheEpisodeStaysOpen() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 120, pressure: .warning, swap: 60 * MB)
        #expect(detector.status == .thrashing)
        // The offender quits: three quiet samples are enough for the menu, while notifications wait minutes.
        _ = feed(&detector, from: 120, seconds: 15, pressure: .normal, swap: 0)
        #expect(detector.state == .thrashing)
        #expect(detector.status == .recovering)
        // Heavy swapping again shows at once.
        _ = feed(&detector, from: 135, seconds: 15, pressure: .warning, swap: 60 * MB)
        #expect(detector.status == .thrashing)
    }

    @Test func statusIsCalmAsSoonAsPressureAndSwapSettle() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 10, pressure: .warning, swap: 0)
        #expect(detector.status == .elevated)
        _ = feed(&detector, from: 10, seconds: 15, pressure: .normal, swap: 0)
        // The detector holds elevated for a minute; the menu doesn't.
        #expect(detector.state == .elevated)
        #expect(detector.status == .calm)
    }

    @Test func oneBurstDoesNotRaiseTheStatus() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 30, pressure: .normal, swap: 0)
        // One 5-second burst at 50 MB/s averages to under 20 MB/s over three samples.
        detector.ingest(MemorySample(time: 30, pressure: .normal, swapInRate: 50 * MB, swapOutRate: 0))
        #expect(detector.status == .calm)
    }

    @Test func swapUpAtNormalPressureDoesNotSayPressureIsUp() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 30, pressure: .normal, swap: 30 * MB)
        #expect(detector.status == .elevated)
        #expect(detector.latestPressure == .normal)
        #expect(detector.status.headline(pressure: detector.latestPressure) == "Swap traffic is up")
    }

    @Test func headlinesNeverContradictPressure() {
        let statuses: [MemoryStatus] = [.calm, .elevated, .recovering, .thrashing]
        for status in statuses {
            #expect(!status.headline(pressure: .normal).contains("pressure"))
            #expect(!status.headline(pressure: .warning).contains("critical"))
        }
        #expect(MemoryStatus.elevated.headline(pressure: .critical) == "Memory pressure is critical")
    }

    @Test func statusFollowsTheSwapRateItReports() {
        var detector = ThrashingDetector()
        _ = feed(&detector, from: 0, seconds: 30, pressure: .normal, swap: 0)
        for rate in [0.0, 10, 19, 21, 50] {
            _ = feed(&detector, from: 30 + Int(rate) * 100, seconds: 15, pressure: .normal, swap: rate * MB)
            let raised = detector.recentSwapRate >= 20 * MB
            #expect(detector.status == (raised ? .elevated : .calm))
        }
    }

    @Test func thresholdsAreSettings() {
        var thresholds = ThrashingThresholds()
        thresholds.swapRate = 100 * MB
        var detector = ThrashingDetector(thresholds: thresholds)
        #expect(feed(&detector, from: 0, seconds: 120, pressure: .warning, swap: 60 * MB).isEmpty)
    }
}

@Suite struct ThrashingFixtureTests {
    @Test func calmBaselineRaisesNoThrashingAlert() throws {
        let result = Replay.run(try Fixtures.load("calm-baseline"))
        #expect(!result.events.contains { $0.alert.kind == .thrashing })
        #expect(!result.transitions.contains { $0.state == "thrashing" })
    }

    @Test func syntheticEpisodeAlertsWithinAMinuteAndNamesTheGrowingApp() throws {
        let result = Replay.run(try Fixtures.load("thrashing-synthetic"))
        let alerts = result.events.filter { $0.alert.kind == .thrashing }
        // Swapping starts at 5:00.
        let first = try #require(alerts.first)
        #expect(first.offset > 300 && first.offset <= 360)
        #expect(first.message.title == "Your Mac is short on memory")
        // The top app changes from Xcode to Chrome mid-episode, which earns one reminder naming Chrome.
        #expect(alerts.count == 2)
        guard case .thrashing(let reminder) = alerts[1].alert else { return }
        #expect(reminder.isReminder)
        #expect(reminder.topApp?.name == "Google Chrome")
        #expect(alerts[1].message.actionTitles.first == "Quit Google Chrome")
        #expect(alerts[1].message.body.contains("Google Chrome 7.6 GB (up 2.6 GB in the last 15 minutes)"))
        // One start and one end: no flapping.
        #expect(result.transitions.filter { $0.state == "thrashing" }.count == 1)
    }

    /// Recorded on 2026-11-22 with `just record-thrashing`: calm until 2:00, `just thrash` grows and holds 9.75 GB
    /// (its own pages swap from about 2:45, 330 to 370 MB/s), lets go at 7:56, then calm. See thresholds.md.
    @Test func realEpisodeAlertsOnceNamingTheHogAndEnds() throws {
        let result = Replay.run(try Fixtures.load("thrashing-real"))
        let alerts = result.events.filter { $0.alert.kind == .thrashing }
        // Swapping out idle apps at normal pressure (2:00 to 2:40) isn't thrashing; the hog's own paging is.
        let first = try #require(alerts.first)
        #expect(first.offset >= 165 && first.offset <= 225)
        #expect(first.message.actionTitles.first == "Quit Python")
        // No reminder once the hog has quit, even though the top app changes while the episode winds down.
        #expect(alerts.count == 1)
        let starts = result.transitions.filter { $0.detector == "thrashing" && $0.state == "thrashing" }
        #expect(starts.count == 1)
        // Swap traffic falls under the exit level by 8:45; the episode ends three quiet minutes later.
        let end = try #require(result.transitions.first { $0.detector == "thrashing" && $0.offset > 476 })
        #expect(end.offset >= 476 + 180 && end.offset <= 476 + 300)
    }

    @Test func flappingPressureHoldsOneEpisode() throws {
        let result = Replay.run(try Fixtures.load("flapping-pressure"))
        let thrashingStarts = result.transitions.filter { $0.detector == "thrashing" && $0.state == "thrashing" }
        #expect(thrashingStarts.count == 1)
        // The first ten minutes of short bursts must not count.
        #expect((thrashingStarts.first?.offset ?? 0) >= 600)
        // Flapping for twenty minutes keeps the episode open; the 15-minute reminder fires once.
        let alerts = result.events.filter { $0.alert.kind == .thrashing }
        #expect(alerts.count == 2)
        // Ends three minutes after the flapping stops at 32:00.
        let end = try #require(result.transitions.first { $0.detector == "thrashing" && $0.offset > 1920 })
        #expect(end.offset >= 1920 + 180 && end.offset <= 1920 + 240)
    }
}
