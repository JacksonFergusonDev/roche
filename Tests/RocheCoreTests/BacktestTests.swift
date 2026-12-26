import Foundation
import Testing

@testable import RocheCore

@Suite struct BacktestTests {
    let total: UInt64 = 500_000_000_000

    func disk(_ time: Double, _ free: Double) -> DiskSample {
        DiskSample(
            time: time, availableBytes: UInt64(free * GB), importantAvailableBytes: UInt64(free * GB),
            totalBytes: total)
    }

    func memory(_ time: Double, swap: Double, pressure: PressureLevel = .warning) -> MemorySample {
        MemorySample(time: time, pressure: pressure, swapInRate: swap, swapOutRate: 0)
    }

    func thrashing(_ time: Double, app: String = "Floorp", pressure: PressureLevel = .warning) -> Alert {
        let group = AppGroup(key: app, name: app, bundlePath: nil, footprintBytes: 1, processCount: 1, largestPID: 1)
        return .thrashing(
            ThrashingAlert(
                time: time, episodeStart: time, pressure: pressure, swapRate: 0, physicalBytes: 0,
                apps: [AlertApp(group: group, growth: nil)], topAppQuittable: false))
    }

    func diskAlert(_ time: Double, _ reason: DiskAlertReason, free: Double) -> Alert {
        .disk(
            DiskAlert(
                time: time, reason: reason,
                forecast: DiskForecast(
                    time: time, availableBytes: UInt64(free * GB), totalBytes: total, longSlope: nil, shortSlope: nil)))
    }

    @Test func episodesAreRunsWithinHalfAnHourAndRepeatsSayWhetherTheyAddedAnything() {
        let counts = Backtest.counts([
            thrashing(0),
            thrashing(600),  // nothing new
            thrashing(1200, app: "rustc"),  // a different app
            thrashing(1800, app: "rustc", pressure: .critical),  // worse
            thrashing(1800 + 1801, app: "rustc"),  // over half an hour later: a new episode
        ])
        #expect(counts == Backtest.Counts(alerts: 5, episodes: 2, repeats: 3, repeatsWithNothingNew: 1))
    }

    @Test func aDiskRepeatAddsSomethingWhenItIsStrongerOrFreeSpaceIsATenthLower() {
        let counts = Backtest.counts([
            diskAlert(0, .floor, free: 20),
            diskAlert(60, .floor, free: 19),
            diskAlert(120, .floor, free: 17),
            diskAlert(180, .urgent, free: 17),
            diskAlert(240, .floor, free: 17),
        ])
        #expect(counts.repeats == 4)
        #expect(counts.repeatsWithNothingNew == 2)
    }

    @Test func aLowDiskPeriodEndsAfterHalfAnHourAboveTheFloorAndAGapDoesNotCount() {
        // The floor on this disk is 25 GB.
        var samples = [disk(0, 30), disk(60, 20), disk(120, 4)]
        // Back above for 10 minutes, then asleep for a day: not half an hour of watching it stay there.
        samples += (3...13).map { disk(Double($0) * 60, 30) }
        samples.append(disk(90_000, 30))
        samples.append(disk(90_060, 22))
        samples += (1...31).map { disk(90_060 + Double($0) * 60, 30) }
        // A second period, once the first has closed.
        samples.append(disk(95_000, 10))
        let periods = Backtest.lowDiskPeriods(samples, thresholds: DiskThresholds())
        #expect(periods.map(\.start) == [60, 95_000])
        #expect(periods.map(\.end) == [90_060, 95_000])
        #expect(periods.map(\.reachedCritical) == [true, false])
        #expect(periods.first?.lowestBytes == UInt64(4 * GB))
    }

    @Test func aFallAcrossAGapStartsItsPeriodAfterTheGapAndGivesNoWarningTime() {
        let samples = [disk(0, 100), disk(1000, 4), disk(1060, 3)]
        let periods = Backtest.lowDiskPeriods(samples, thresholds: DiskThresholds())
        #expect(periods.map(\.start) == [1000])
        // An alert from before the gap warned of it, but nobody was watching on the way down.
        let warned = Backtest.warned(periods[0], by: [0], disk: samples, thresholds: DiskThresholds())
        #expect(warned.firstAlert == 0)
        #expect(warned.warningTime == nil)
    }

    @Test func storedAlertsLowerThePeriodThatSamplesUnderOneGigabyteLeaveOut() {
        // Samples stop at 3 GB and resume two hours later, above the floor. The alert in between read 200 MB.
        let samples = [disk(0, 20), disk(60, 8), disk(7260, 100), disk(10_000, 100)]
        let periods = Backtest.lowDiskPeriods(
            samples, thresholds: DiskThresholds(),
            alerts: [diskAlert(3000, .critical, free: 0.2), diskAlert(9000, .floor, free: 0.1)])
        #expect(periods.map(\.lowestBytes) == [UInt64(0.2 * GB)])
        #expect(periods.map(\.reachedCritical) == [true])
    }

    @Test func warningTimeRunsToCriticalAndIsLeftOutAcrossAGap() {
        let samples = [disk(0, 24), disk(60, 20), disk(120, 10), disk(180, 4), disk(240, 2)]
        let periods = Backtest.lowDiskPeriods(samples, thresholds: DiskThresholds())
        let warned = Backtest.warned(periods[0], by: [60], disk: samples, thresholds: DiskThresholds())
        #expect(warned.firstAlert == 60)
        #expect(warned.warningTime == 120)

        let gapped = [disk(0, 24), disk(60, 20), disk(10_000, 4)]
        let across = Backtest.warned(
            Backtest.lowDiskPeriods(gapped, thresholds: DiskThresholds())[0], by: [60], disk: gapped,
            thresholds: DiskThresholds())
        #expect(across.firstAlert == 60)
        #expect(across.warningTime == nil)

        let missed = Backtest.warned(periods[0], by: [], disk: samples, thresholds: DiskThresholds())
        #expect(missed.firstAlert == nil)
        #expect(missed.warningTime == nil)
    }

    @Test func thrashingDelayCountsFromWhereSwappingStayedOverTheThreshold() {
        let calm = stride(from: 0.0, to: 100, by: 5).map { memory($0, swap: 0) }
        let heavy = stride(from: 100.0, through: 160, by: 5).map { memory($0, swap: 120 * MB) }
        // The 15-second average reaches 40 MB/s with the first heavy sample.
        let delays = Backtest.delays([thrashing(160)], memory: calm + heavy, thresholds: ThrashingThresholds())
        #expect(delays == [60])
        // A gap ends the stretch, and an alert older than the samples isn't counted.
        let gapped = heavy.filter { $0.time < 110 || $0.time > 145 }
        #expect(Backtest.delays([thrashing(160)], memory: gapped, thresholds: ThrashingThresholds()) == [10])
        #expect(Backtest.delays([thrashing(1)], memory: heavy, thresholds: ThrashingThresholds()).isEmpty)
    }

    @Test func runScoresWhatItReplaysApartFromWhatWasStored() {
        // Two hours at 40 GB free, then down to 2 GB over half an hour, with an hour asleep in the first stretch.
        var samples = (0..<60).map { disk(Double($0) * 60, 40) }
        samples += (0..<60).map { disk(7200 + Double($0) * 60, 40) }
        samples += (1...30).map { disk(10_740 + Double($0) * 60, 40 - Double($0) * 38 / 30) }
        let history = Backtest.History(
            disk: samples, alerts: [diskAlert(11_400, .floor, free: 25)], unreadableAlerts: 1)
        let report = Backtest.run(history)

        #expect(report.diskReplayed?.gaps == 1)
        #expect(report.diskReplayed?.monitored == Double(59 + 59 + 30) * 60)
        #expect(report.memoryReplayed == nil)
        #expect(report.replayed.lowDiskPeriods.count == 1)
        #expect(report.replayed.missedPeriods == 0)
        #expect(report.replayed.criticalAlerts == 1)
        #expect(report.replayed.alerts == report.events.filter(\.delivered).count)
        #expect(report.replayed.disk.inReplayedPeriod == report.replayed.disk.alerts)
        #expect(report.replayed.disk.perWatchedDay == Double(report.replayed.disk.alerts) / (148.0 * 60 / 86_400))
        #expect(report.replayed.memory.perWatchedDay == nil)
        #expect(report.replayed.disk.perCalendarDay == nil)
        #expect(report.replayed.heldByCeiling == 0)
        #expect(report.stored.heldByCeiling == nil)
        #expect(report.stored.alerts == 1)
        #expect(report.stored.lowDiskPeriods.first?.firstAlert == 11_400)
        #expect(report.unreadableStoredAlerts == 1)

        let later = Backtest.run(history, since: 100_000)
        #expect(later.replayed.alerts == 0)
        #expect(later.stored.alerts == 0)
        #expect(later.diskReplayed == nil)
    }

    @Test func ratesUseEachKindsOwnTimeAndStoredOnesStartAtSince() {
        let day = 86_400.0
        // Four days of disk history and the last day of memory history, both without gaps.
        let disks = stride(from: 0.0, through: 4 * day, by: 300).map { disk($0, 400) }
        let memories = stride(from: 3 * day, through: 4 * day, by: 30).map { memory($0, swap: 0) }
        let history = Backtest.History(
            memory: memories, disk: disks,
            alerts: [thrashing(0.5 * day), thrashing(3.5 * day), diskAlert(3.5 * day, .floor, free: 20)], start: 0)

        let all = Backtest.run(history).stored
        #expect(all.memory.alerts == 2)
        #expect(all.memory.inReplayedPeriod == 1)
        #expect(all.memory.perWatchedDay == 1)
        #expect(all.disk.perWatchedDay == 0.25)
        #expect(all.memory.perCalendarDay == 0.5)

        // The window starts at `since`, not at the first alert after it.
        let recent = Backtest.run(history, since: 2 * day)
        #expect(recent.storedWindow == 2 * day)
        #expect(recent.stored.memory.perCalendarDay == 0.5)
    }

    @Test func dropsWithNoFolderMeasurementsAreCountedApart() {
        func alert(_ time: Double, buckets: [BucketGrowth]) -> Alert {
            guard case .disk(var alert) = diskAlert(time, .floor, free: 20) else { fatalError() }
            alert.growth = GrowthReport(window: 3600, buckets: buckets, freeDrop: 1_000_000_000)
            return .disk(alert)
        }
        let grown = BucketGrowth(path: "/a", startBytes: 0, endBytes: 500_000_000)
        let score = Backtest.run(Backtest.History(alerts: [alert(0, buckets: []), alert(60, buckets: [grown])])).stored
        #expect(score.unmeasuredDrops == 1)
        #expect(score.explainedShare?.count == 1)
        #expect(score.explainedShare?.median == 0.5)
    }

    @Test func overridesApplyWithinSafeRanges() {
        #expect(Backtest.Overrides().settings == nil)
        let settings = Backtest.Overrides(
            swapThresholdMB: 100, renotifyMinutes: 30, diskRenotifyMinutes: 10, diskFloorGB: 20, urgentMinutes: 40
        ).settings
        #expect(settings?.thrashing.swapRate == 100 * MB)
        #expect(settings?.thrashing.renotifyAfter == 1800)
        #expect(settings?.disk.renotifyGap == 600)
        #expect(settings?.disk.floorBytes == 20_000_000_000)
        #expect(settings?.disk.urgentHorizon == 2400)
        #expect(Backtest.Overrides(renotifyMinutes: 1).settings?.thrashing.renotifyAfter == 300)
        #expect(Backtest.Overrides(diskFloorGB: 1e30).settings?.disk.floorBytes == 200_000_000_000)
        for bad in [Double.nan, .infinity, -1] {
            #expect(!Backtest.Overrides(diskFloorGB: bad).isValid)
            #expect(Backtest.Overrides(diskFloorGB: bad).settings == nil)
        }
    }

    @Test func replayHoldsAlertsOverTheCeiling() throws {
        var budget = NotificationBudget()
        budget.limit = 1
        let result = Replay.run(try Fixtures.load("thrashing-synthetic"), budget: budget)
        #expect(result.events.map(\.delivered) == [true, false])
        #expect(Replay.run(try Fixtures.load("thrashing-synthetic")).events.allSatisfy { $0.delivered == nil })
    }

    @Test func historyIsReadFromTheDatabase() async throws {
        let directory = try TemporaryDirectory()
        let store = try Store(url: directory.file("roche.sqlite"))
        try await store.write(
            SampleBatch(
                memory: [memory(1000, swap: 0)], disk: [disk(1000, 100)],
                bucketSizes: [
                    BucketSize(time: 100, path: "/a", bytes: 1, status: .ok),
                    BucketSize(time: 200, path: "/a", bytes: 2, status: .ok),
                ]))
        let alert = thrashing(1000)
        let payload = String(decoding: try JSONEncoder().encode(alert), as: UTF8.self)
        try await store.recordAlert(time: 1000, kind: "thrashing", title: "", body: "", payload: payload)
        try await store.recordAlert(time: 2000, kind: "disk", title: "", body: "", payload: "{}")

        let history = try await store.backtestHistory()
        #expect(history.alerts == [alert])
        #expect(history.unreadableAlerts == 1)
        #expect(history.start == 1000)
        #expect(history.buckets.count == 2)

        // Folder sizes from before the warm-up keep only the last one per folder.
        let recent = try await store.backtestHistory(since: 200 + Backtest.warmUp + 1)
        #expect(recent.buckets.map(\.bytes) == [2])
    }
}

@Suite struct RestartedThrashingTests {
    /// Bursts at 1, 8 and 15 minutes with the same app, then one at 25 with another. Each is its own episode, and each
    /// one says so, however soon it follows the last.
    @Test func swappingThatStopsAndStartsAgainAlertsEveryTime() throws {
        let events = Replay.run(try Fixtures.load("thrashing-restarts")).events
        #expect(events.map(\.offset) == [100, 520, 940, 1540])
    }
}
