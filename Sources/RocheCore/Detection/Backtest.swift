import Foundation

/// Replays stored history through the detectors and scores the alerts, so a change to the alert rules can be judged on
/// what really happened. See engineering/decisions/backtest.md.
public enum Backtest {
    /// Alerts of one kind within this of the one before belong to one episode.
    public static let episodeGap: TimeInterval = 30 * 60
    /// A disk repeat needs free space this much lower than at the last alert to say something new.
    public static let meaningfulDiskFall = 0.1
    /// Samples further apart than these were not monitored in between: the Mac slept or Roche wasn't running.
    public static let memoryGap: TimeInterval = 30
    public static let diskGap: TimeInterval = 5 * 60
    /// Options that change the rules for one side of a comparison.
    public struct Overrides: Sendable, Equatable {
        public var swapThresholdMB: Double?
        public var renotifyMinutes: Double?
        public var diskRenotifyMinutes: Double?
        public var diskFloorGB: Double?
        public var urgentMinutes: Double?

        public init(
            swapThresholdMB: Double? = nil, renotifyMinutes: Double? = nil, diskRenotifyMinutes: Double? = nil,
            diskFloorGB: Double? = nil, urgentMinutes: Double? = nil
        ) {
            self.swapThresholdMB = swapThresholdMB
            self.renotifyMinutes = renotifyMinutes
            self.diskRenotifyMinutes = diskRenotifyMinutes
            self.diskFloorGB = diskFloorGB
            self.urgentMinutes = urgentMinutes
        }

        private var values: [Double?] {
            [swapThresholdMB, renotifyMinutes, diskRenotifyMinutes, diskFloorGB, urgentMinutes]
        }

        /// Whether every value given is a number that isn't negative.
        public var isValid: Bool { values.allSatisfy { $0.map { $0.isFinite && $0 >= 0 } ?? true } }

        /// The defaults with these changes, held to the app's safe ranges, or nil when there are none.
        public var settings: RocheSettings? {
            guard isValid, values.contains(where: { $0 != nil }) else { return nil }
            var settings = RocheSettings()
            if let swapThresholdMB { settings.thrashing.swapRate = swapThresholdMB * 1024 * 1024 }
            if let renotifyMinutes { settings.thrashing.renotifyAfter = renotifyMinutes * 60 }
            if let diskRenotifyMinutes { settings.disk.renotifyGap = diskRenotifyMinutes * 60 }
            if let diskFloorGB { settings.disk.floorBytes = UInt64(min(diskFloorGB, 200) * 1_000_000_000) }
            if let urgentMinutes { settings.disk.urgentHorizon = urgentMinutes * 60 }
            return settings.sanitized()
        }
    }

    /// How long before `since` to feed the detectors.
    public static let warmUp: TimeInterval = 25 * 3600
    /// An alert this long before a low-disk period counts as warning of it.
    static let warningLead: TimeInterval = 3600

    public struct History: Sendable {
        public var memory: [MemorySample]
        public var apps: [AppSample]
        public var disk: [DiskSample]
        public var buckets: [BucketSize]
        /// Alerts Roche raised at the time, oldest first.
        public var alerts: [Alert]
        /// Stored alerts this build couldn't read.
        public var unreadableAlerts: Int
        /// The oldest record in the database, which can be older than what was loaded.
        public var start: TimeInterval?

        public init(
            memory: [MemorySample] = [], apps: [AppSample] = [], disk: [DiskSample] = [],
            buckets: [BucketSize] = [], alerts: [Alert] = [], unreadableAlerts: Int = 0, start: TimeInterval? = nil
        ) {
            self.start = start
            self.memory = memory
            self.apps = apps
            self.disk = disk
            self.buckets = buckets
            self.alerts = alerts
            self.unreadableAlerts = unreadableAlerts
        }

        /// The samples in time order. Where times tie, the order the app takes them in.
        var records: [FixtureRecord] {
            let all =
                memory.map(FixtureRecord.memory) + apps.map(FixtureRecord.apps) + buckets.map(FixtureRecord.bucket)
                + disk.map(FixtureRecord.disk)
            return all.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
                .map(\.element)
        }
    }

    /// The stretch of one kind of sample the history holds.
    public struct Coverage: Codable, Sendable, Equatable {
        public var from: TimeInterval
        public var until: TimeInterval
        /// Time between samples that were close enough together to count as monitored.
        public var monitored: TimeInterval
        public var gaps: Int

        init?(_ times: [TimeInterval], maximumGap: TimeInterval) {
            guard let first = times.first, let last = times.last else { return nil }
            var monitored: TimeInterval = 0
            var gaps = 0
            for (a, b) in zip(times, times.dropFirst()) {
                if b - a > maximumGap { gaps += 1 } else { monitored += b - a }
            }
            (from, until, self.monitored, self.gaps) = (first, last, monitored, gaps)
        }
    }

    public struct Spread: Codable, Sendable, Equatable {
        public var count: Int
        public var median: Double
        public var minimum: Double
        public var maximum: Double

        init?(_ values: [Double]) {
            guard !values.isEmpty else { return nil }
            count = values.count
            median = DiskForecaster.median(values)
            minimum = values.min() ?? 0
            maximum = values.max() ?? 0
        }
    }

    /// Counts for the alerts of one kind.
    public struct Counts: Codable, Sendable, Equatable {
        public var alerts = 0
        public var episodes = 0
        public var repeats = 0
        /// Repeats with the same cause and no meaningful worsening.
        public var repeatsWithNothingNew = 0
        /// Alerts sent while this kind's history can be replayed.
        public var inReplayedPeriod = 0
        /// `inReplayedPeriod` divided by the days of this kind's samples watched.
        public var perWatchedDay: Double?
        /// `alerts` divided by the calendar days scored. Only for stored alerts.
        public var perCalendarDay: Double?
    }

    /// A stretch with free space under the alert floor.
    public struct LowDiskPeriod: Codable, Sendable, Equatable {
        public var start: TimeInterval
        public var end: TimeInterval
        public var lowestBytes: UInt64
        public var reachedCritical: Bool
        /// The first alert that warned of this period, from an hour before it began.
        public var firstAlert: TimeInterval?
        /// From that alert until free space reached the critical level, or else its lowest point. Nil without an
        /// alert, or when Roche wasn't watching for part of the way.
        public var warningTime: TimeInterval?
    }

    public struct Score: Codable, Sendable, Equatable {
        public var alerts = 0
        /// Alerts raised but held back by the notification ceiling. Not counted in `alerts`. Nil for stored alerts,
        /// since whether they were delivered isn't recorded.
        public var heldByCeiling: Int?
        public var criticalAlerts = 0
        public var memory = Counts()
        public var disk = Counts()
        public var lowDiskPeriods: [LowDiskPeriod] = []
        /// Seconds of warning before critical free space or the low point.
        public var warningTime: Spread?
        /// Seconds from sustained swapping starting to the episode's first alert.
        public var thrashingDelay: Spread?
        /// For disk alerts after a drop with folders measured, the share of it the named folders grew by, from 0 to 1.
        public var explainedShare: Spread?
        /// Disk alerts after a drop when folders weren't measured, so there was nothing to name.
        public var unmeasuredDrops = 0

        public var missedPeriods: Int { lowDiskPeriods.filter { $0.firstAlert == nil }.count }
    }

    public struct Report: Codable, Sendable, Equatable {
        /// Where disk history can be replayed.
        public var diskReplayed: Coverage?
        /// Where memory history can be replayed. Before this the replay sees only the disk.
        public var memoryReplayed: Coverage?
        public var storedAlertsFrom: TimeInterval?
        public var storedAlertsUntil: TimeInterval?
        /// The calendar time stored alerts are counted over.
        public var storedWindow: TimeInterval?
        /// What the detectors would do now.
        public var replayed: Score
        /// What Roche did at the time, over everything it kept.
        public var stored: Score
        public var unreadableStoredAlerts: Int
        /// The replayed alerts, for comparing two sets of rules.
        public var events: [Event]
    }

    public struct Event: Codable, Sendable, Equatable {
        public var alert: Alert
        public var delivered: Bool
    }

    /// Replays `history` with `settings`. `since` drops earlier alerts and periods from the score. Periods, onsets and
    /// critical levels are judged with `reference`, so two sets of settings are scored against the same facts.
    public static func run(
        _ history: History, settings: RocheSettings = RocheSettings(), reference: RocheSettings = RocheSettings(),
        since: TimeInterval = 0
    ) -> Report {
        let result = Replay.run(history.records, settings: settings, budget: NotificationBudget())
        let events = result.events.map { Event(alert: $0.alert, delivered: $0.delivered ?? true) }
            .filter { $0.alert.time >= since }
        let disk = history.disk.filter { $0.time >= since }
        let memory = history.memory.filter { $0.time >= since }
        let diskCoverage = Coverage(disk.map(\.time), maximumGap: diskGap)
        let memoryCoverage = Coverage(memory.map(\.time), maximumGap: memoryGap)
        let storedAlerts = history.alerts.filter { $0.time >= since }
        let periods = lowDiskPeriods(disk, thresholds: reference.disk, alerts: storedAlerts)

        func rated(_ score: inout Score, _ delivered: [Alert]) {
            func rate(_ counts: inout Counts, _ kind: AlertKind, _ coverage: Coverage?) {
                guard let coverage else { return }
                counts.inReplayedPeriod =
                    delivered.filter { $0.kind == kind && $0.time >= coverage.from && $0.time <= coverage.until }.count
                counts.perWatchedDay = perDay(counts.inReplayedPeriod, over: coverage.monitored)
            }
            rate(&score.memory, .thrashing, memoryCoverage)
            rate(&score.disk, .disk, diskCoverage)
            score.thrashingDelay = Spread(delays(delivered, memory: memory, thresholds: reference.thrashing))
        }

        var replayed = score(events, periods: periods, disk: disk, thresholds: reference.disk)
        rated(&replayed, events.filter(\.delivered).map(\.alert))

        var stored = score(
            storedAlerts.map { Event(alert: $0, delivered: true) }, periods: periods, disk: disk,
            thresholds: reference.disk)
        rated(&stored, storedAlerts)
        stored.heldByCeiling = nil
        // From `since`, or from where the history starts if that's later, to the last thing recorded.
        let from = (history.start ?? storedAlerts.first?.time).map { max($0, since) }
        let until = [storedAlerts.last?.time, diskCoverage?.until, memoryCoverage?.until].compactMap { $0 }.max()
        let window = from.flatMap { from in until.map { max(0, $0 - from) } }
        if let window {
            stored.memory.perCalendarDay = perDay(stored.memory.alerts, over: window)
            stored.disk.perCalendarDay = perDay(stored.disk.alerts, over: window)
        }

        return Report(
            diskReplayed: diskCoverage, memoryReplayed: memoryCoverage, storedAlertsFrom: storedAlerts.first?.time,
            storedAlertsUntil: storedAlerts.last?.time, storedWindow: window, replayed: replayed, stored: stored,
            unreadableStoredAlerts: history.unreadableAlerts, events: events)
    }

    /// Less than an hour of history says nothing about a day.
    static func perDay(_ alerts: Int, over seconds: TimeInterval) -> Double? {
        seconds >= 3600 ? Double(alerts) / (seconds / 86_400) : nil
    }

    // MARK: Alerts

    static func score(
        _ events: [Event], periods: [LowDiskPeriod], disk: [DiskSample], thresholds: DiskThresholds
    ) -> Score {
        var score = Score()
        let delivered = events.filter(\.delivered).map(\.alert)
        score.alerts = delivered.count
        // A retry of a held warning is the same warning.
        score.heldByCeiling =
            events.filter {
                if case .disk(let alert) = $0.alert, alert.retryingNotification == true { return false }
                return !$0.delivered
            }.count
        score.criticalAlerts =
            delivered.filter { if case .disk(let alert) = $0 { alert.reason == .critical } else { false } }.count
        score.memory = counts(delivered.filter { $0.kind == .thrashing })
        score.disk = counts(delivered.filter { $0.kind == .disk })
        let drops = delivered.compactMap { alert -> GrowthReport? in
            guard case .disk(let alert) = alert, let growth = alert.growth,
                growth.freeDrop >= GrowthReport.smallestDrop
            else { return nil }
            return growth
        }
        // No folder with two sizes to compare, or Roche saying at the time that it was behind.
        let measured = drops.filter { !$0.buckets.isEmpty && $0.unmeasured != true }
        score.unmeasuredDrops = drops.count - measured.count
        score.explainedShare = Spread(
            measured.map { min(1, max(0, Double($0.namedGrowth) / Double($0.freeDrop))) })
        let diskTimes = delivered.filter { $0.kind == .disk }.map(\.time)
        score.lowDiskPeriods = periods.map { warned($0, by: diskTimes, disk: disk, thresholds: thresholds) }
        score.warningTime = Spread(score.lowDiskPeriods.compactMap(\.warningTime))
        return score
    }

    static func counts(_ alerts: [Alert]) -> Counts {
        var counts = Counts()
        var previous: Alert?
        for alert in alerts {
            counts.alerts += 1
            if let previous, alert.time - previous.time <= episodeGap {
                counts.repeats += 1
                if addsNothing(alert, after: previous) { counts.repeatsWithNothingNew += 1 }
            } else {
                counts.episodes += 1
            }
            previous = alert
        }
        return counts
    }

    /// Memory: the same app on top and pressure no higher. Disk: no stronger reason and free space not a tenth lower.
    static func addsNothing(_ alert: Alert, after previous: Alert) -> Bool {
        switch (previous, alert) {
        case (.thrashing(let before), .thrashing(let now)):
            now.topApp?.key == before.topApp?.key && now.pressure <= before.pressure
        case (.disk(let before), .disk(let now)):
            now.reason <= before.reason
                && Double(now.forecast.availableBytes)
                    > Double(before.forecast.availableBytes) * (1 - meaningfulDiskFall)
        default: false
        }
    }

    // MARK: Low disk

    /// Periods under the floor, each ending once free space has been back above it for `clearDuration` of monitored
    /// time. A gap in the samples neither starts nor ends one.
    ///
    /// Roche saves no samples under `Health.historyFloorBytes`, so the worst of a shortage is a gap. It still saves its
    /// alerts, and what they read lowers the period's lowest point.
    static func lowDiskPeriods(
        _ disk: [DiskSample], thresholds: DiskThresholds, alerts: [Alert] = []
    ) -> [LowDiskPeriod] {
        var periods: [LowDiskPeriod] = []
        var open: LowDiskPeriod?
        var above: TimeInterval = 0
        var previous: TimeInterval?
        for sample in disk {
            let monitored = previous.map { sample.time - $0 <= diskGap ? sample.time - $0 : 0 } ?? 0
            previous = sample.time
            let critical = thresholds.isCritical(
                availableBytes: sample.availableBytes, totalBytes: sample.totalBytes)
            if sample.availableBytes < thresholds.floor(totalBytes: sample.totalBytes) {
                above = 0
                var period =
                    open
                    ?? LowDiskPeriod(
                        start: sample.time, end: sample.time, lowestBytes: sample.availableBytes,
                        reachedCritical: false)
                period.end = sample.time
                period.lowestBytes = min(period.lowestBytes, sample.availableBytes)
                period.reachedCritical = period.reachedCritical || critical
                open = period
            } else if let period = open {
                above += monitored
                if above >= thresholds.clearDuration {
                    periods.append(period)
                    open = nil
                }
            }
        }
        if let open { periods.append(open) }
        let readings = alerts.compactMap { alert -> DiskForecast? in
            if case .disk(let alert) = alert { alert.forecast } else { nil }
        }
        return periods.map { period in
            var period = period
            // Up to half an hour after the last low sample, or up to the next sample if the gap is longer.
            let next = disk.first { $0.time > period.end }?.time ?? period.end
            let until = max(period.end + thresholds.clearDuration, next)
            for reading in readings where reading.time >= period.start && reading.time <= until {
                period.lowestBytes = min(period.lowestBytes, reading.availableBytes)
                period.reachedCritical =
                    period.reachedCritical
                    || thresholds.isCritical(availableBytes: reading.availableBytes, totalBytes: reading.totalBytes)
            }
            return period
        }
    }

    static func warned(
        _ period: LowDiskPeriod, by alerts: [TimeInterval], disk: [DiskSample], thresholds: DiskThresholds
    ) -> LowDiskPeriod {
        var period = period
        guard let first = alerts.first(where: { $0 >= period.start - warningLead && $0 <= period.end }) else {
            return period
        }
        period.firstAlert = first
        let inside = disk.filter { $0.time >= period.start && $0.time <= period.end }
        let target =
            inside.first { thresholds.isCritical(availableBytes: $0.availableBytes, totalBytes: $0.totalBytes) }
            ?? inside.min { $0.availableBytes < $1.availableBytes }
        guard let target else { return period }
        let way = disk.filter { $0.time >= first && $0.time <= target.time }.map(\.time)
        let watched = zip(way, way.dropFirst()).allSatisfy { $1 - $0 <= diskGap }
        if watched { period.warningTime = max(0, target.time - first) }
        return period
    }

    // MARK: Thrashing

    /// For each episode's first alert, how long swapping had already been at or above the threshold: back through the
    /// samples whose 15-second average was, without a gap. Alerts older than the memory samples are left out.
    static func delays(_ alerts: [Alert], memory: [MemorySample], thresholds: ThrashingThresholds) -> [Double] {
        var delays: [Double] = []
        var previous: TimeInterval?
        for case .thrashing(let alert) in alerts {
            defer { previous = alert.time }
            if let previous, alert.time - previous <= episodeGap { continue }
            guard var index = lastIndex(in: memory, atOrBefore: alert.time),
                alert.time - memory[index].time <= memoryGap
            else { continue }
            var onset: TimeInterval?
            while index >= 0 {
                let time = memory[index].time
                if let onset, onset - time > memoryGap { break }
                var low = index
                while low > 0, memory[low - 1].time > time - ThrashingDetector.statusWindow { low -= 1 }
                let average = memory[low...index].map(\.swapRate).reduce(0, +) / Double(index - low + 1)
                guard average >= thresholds.swapRate else { break }
                onset = time
                index -= 1
            }
            // Critical pressure alone can raise an alert with little swapping: there's no onset to measure from.
            if let onset { delays.append(alert.time - onset) }
        }
        return delays
    }

    private static func lastIndex(in memory: [MemorySample], atOrBefore time: TimeInterval) -> Int? {
        var low = 0
        var high = memory.count
        while low < high {
            let mid = (low + high) / 2
            if memory[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }
}
