import Foundation

/// Ties the detectors, history and notification policy together. The app feeds it samples on its schedule and
/// posts whatever alerts it returns; `rochectl replay` feeds it a fixture. Same code, same decisions.
public struct MonitorEngine: Sendable {
    public var settings: RocheSettings {
        didSet {
            thrashing.thresholds = settings.thrashing
            disk.thresholds = settings.disk
        }
    }
    public private(set) var thrashing: ThrashingDetector
    public private(set) var disk: DiskDetector
    public var forecaster = DiskForecaster()
    /// Decides whether the top app can be quit gracefully. The app replaces this with an `NSRunningApplication`
    /// check; the default accepts app bundles outside /System.
    public var isQuittable: @Sendable (AppGroup) -> Bool = MonitorEngine.defaultQuittable

    /// Where the command-line groups in the latest app sample came from, by group key. The app and `rochectl` set
    /// this (`OriginResolver`); alerts and the menu both read it through `shownApps`. It plays no part in detection
    /// or in when to notify.
    public var origins: [String: ProcessOrigin] = [:]

    public private(set) var latestMemory: MemorySample?
    public private(set) var latestApps: AppSample?
    public private(set) var latestDisk: DiskSample?
    public private(set) var latestForecast: DiskForecast?
    public private(set) var snapshotCount: Int?
    public private(set) var snoozedUntil: [AlertKind: TimeInterval] = [:]

    private var appHistory: [AppSample] = []
    private var diskHistory: [DiskSample] = []
    /// Disk samples with the swap in use at the time added back to free space. Swap files grow on the disk while
    /// memory is short and shrink once it calms, so the forecast trend leaves them out. Thresholds such as the floor
    /// still use real free space.
    private var trendHistory: [DiskSample] = []
    private var swapUsed: UInt64 = 0
    private var bucketHistory: [BucketSize] = []
    private var trimmedThrough: TimeInterval = 0
    /// When a folder was last measured, for the health checks.
    public private(set) var lastMeasured: TimeInterval?
    /// Whether folder measuring is too far behind to explain a drop (`BucketTracker.isBehind`). The app sets this.
    public var behind = false
    private var thrashingNotice: (time: TimeInterval, topKey: String?)?
    private var diskNotice: DiskMemory?
    private var floorRecovery = SustainedRecovery()
    private var criticalDisk = CriticalDiskNotice()

    public init(settings: RocheSettings = RocheSettings()) {
        self.settings = settings
        thrashing = ThrashingDetector(thresholds: settings.thrashing)
        disk = DiskDetector(thresholds: settings.disk)
    }

    public static let defaultQuittable: @Sendable (AppGroup) -> Bool = { group in
        guard let bundle = group.bundlePath else { return false }
        return !bundle.hasPrefix("/System/")
    }

    // MARK: Persistence across restarts

    /// What the engine remembers about disk notifications, saved by the app so a relaunch doesn't repeat an alert.
    public struct DiskMemory: Codable, Sendable, Equatable {
        public var time: TimeInterval
        public var reason: DiskAlertReason
        public var timeToFull: TimeInterval?
        public var available: UInt64
        /// Set once free space has recovered well above the floor since this notice, so the next fall below it warns
        /// again even while the episode is still open. Missing from notices saved by older versions.
        public var floorRearmed: Bool?
    }

    public struct CriticalDiskMemory: Codable, Sendable, Equatable {
        public var attemptedAt: TimeInterval
        public var accepted: Bool
    }

    public var diskMemory: DiskMemory? { diskNotice }
    public var criticalDiskMemory: CriticalDiskMemory? { criticalDisk.memory }

    /// Restores disk notification memory saved before a restart, if it is recent enough to still apply.
    public mutating func restore(_ memory: DiskMemory, now: TimeInterval, maximumAge: TimeInterval = 86_400) {
        guard now - memory.time < maximumAge else { return }
        diskNotice = memory
        disk.restore(reason: memory.reason)
    }

    public mutating func restoreCriticalDisk(_ memory: CriticalDiskMemory, now: TimeInterval) {
        criticalDisk.restore(memory, now: now)
    }

    public mutating func completeNotification(for alert: Alert, accepted: Bool) {
        guard case .disk(let diskAlert) = alert, diskAlert.reason == .critical else { return }
        criticalDisk.complete(at: diskAlert.time, accepted: accepted)
    }

    // MARK: Inputs

    /// Fills history from the database at launch without running the detectors, so growth figures work at once.
    /// `memory` supplies the swap in use at each disk sample; without it the seeded trend assumes no swap.
    public mutating func seed(
        apps: [AppSample], disk: [DiskSample], buckets: [BucketSize], snapshots: Int?, memory: [MemorySample] = []
    ) {
        appHistory = apps
        diskHistory = disk
        trendHistory = disk.map { Self.withoutSwap($0, swap: Self.swapUsed(at: $0.time, in: memory)) }
        if let last = memory.last { swapUsed = last.swapUsedBytes }
        bucketHistory = buckets
        lastMeasured = buckets.map(\.time).max()
        latestApps = apps.last
        latestDisk = disk.last
        snapshotCount = snapshots
        if let last = disk.last { latestForecast = diskForecast(now: last.time) }
    }

    /// The swap in use at `time`: from the last memory sample at or before it, or the first one after.
    static func swapUsed(at time: TimeInterval, in memory: [MemorySample]) -> UInt64 {
        (memory.last { $0.time <= time } ?? memory.first)?.swapUsedBytes ?? 0
    }

    static func withoutSwap(_ sample: DiskSample, swap: UInt64) -> DiskSample {
        var adjusted = sample
        let (sum, overflow) = sample.availableBytes.addingReportingOverflow(swap)
        adjusted.availableBytes = overflow ? .max : sum
        return adjusted
    }

    /// The trend from `trendHistory`, reported against real free space.
    private func diskForecast(now: TimeInterval) -> DiskForecast? {
        guard var forecast = forecaster.forecast(trendHistory, now: now),
            let latest = diskHistory.last(where: { $0.time <= now })
        else { return nil }
        forecast.availableBytes = latest.availableBytes
        return forecast
    }

    public mutating func ingest(_ sample: MemorySample) -> [Alert] {
        // The detector drops out-of-order samples; drop them here too so `latestMemory` is the sample it last used.
        if let latest = latestMemory, sample.time <= latest.time { return [] }
        latestMemory = sample
        swapUsed = sample.swapUsedBytes
        if case .ended = thrashing.ingest(sample) { thrashingNotice = nil }
        return thrashingAlerts(now: sample.time)
    }

    public mutating func ingest(_ sample: AppSample) -> [Alert] {
        latestApps = sample
        appHistory.append(sample)
        appHistory.removeAll { $0.time < sample.time - 75 * 60 }
        return thrashingAlerts(now: sample.time)
    }

    public mutating func ingest(_ sample: DiskSample) -> [Alert] {
        latestDisk = sample
        diskHistory.append(sample)
        diskHistory.removeAll { $0.time < sample.time - 25 * 3600 }
        trendHistory.append(Self.withoutSwap(sample, swap: swapUsed))
        trendHistory.removeAll { $0.time < sample.time - 2 * forecaster.longWindow }
        guard let forecast = diskForecast(now: sample.time) else { return [] }
        latestForecast = forecast
        if case .cleared = disk.ingest(forecast) { diskNotice = nil }
        let recovered = floorRecovery.observe(
            sample,
            atLeast: Double(settings.disk.floor(totalBytes: sample.totalBytes)) * settings.disk.floorRecoveryFraction,
            for: settings.disk.floorRecoveryDuration)
        if recovered { diskNotice?.floorRearmed = true }
        criticalDisk.observeRecovery(sample, thresholds: settings.disk)
        return diskAlerts(forecast: forecast)
    }

    public mutating func ingest(_ sizes: [BucketSize]) {
        guard let newest = sizes.map(\.time).max() else { return }
        bucketHistory.append(contentsOf: sizes)
        lastMeasured = max(lastMeasured ?? newest, newest)
        // Each folder's last size before that stays, as the starting point if it's deleted. Reports ignore anything
        // else older, so trimming once an hour is enough; with tens of thousands of sizes a day, doing it on every
        // pass isn't cheap.
        let cutoff = newest - 25 * 3600
        // Either direction, so a clock that jumped ahead and came back doesn't stop the trimming.
        guard abs(cutoff - trimmedThrough) >= 3600 else { return }
        trimmedThrough = cutoff
        var last: [String: TimeInterval] = [:]
        for size in bucketHistory where size.time < cutoff { last[size.path] = max(last[size.path] ?? 0, size.time) }
        bucketHistory.removeAll { $0.time < cutoff && $0.time != last[$0.path] }
    }

    public mutating func ingest(_ snapshot: SnapshotCount) {
        snapshotCount = snapshot.count
    }

    public mutating func ingest(_ record: FixtureRecord) -> [Alert] {
        switch record {
        case .memory(let sample): return ingest(sample)
        case .apps(let sample): return ingest(sample)
        case .disk(let sample): return ingest(sample)
        case .bucket(let size):
            ingest([size])
            return []
        }
    }

    public mutating func snooze(_ kind: AlertKind, until: TimeInterval) {
        snoozedUntil[kind] = until
    }

    public mutating func snoozeAll(until: TimeInterval) {
        for kind in AlertKind.allCases { snoozedUntil[kind] = until }
    }

    public mutating func endSnooze() {
        snoozedUntil.removeAll()
    }

    public func isSnoozed(_ kind: AlertKind, at now: TimeInterval) -> Bool {
        (snoozedUntil[kind] ?? 0) > now
    }

    // MARK: Derived views

    public func appGrowth() -> [String: AppGrowth] {
        guard let latest = latestApps else { return [:] }
        return AppGrowth.compute(current: latest, history: appHistory)
    }

    public func growthReport(window: TimeInterval, now: TimeInterval) -> GrowthReport {
        noted(GrowthReport.compute(window: window, now: now, sizes: bucketHistory, disk: diskHistory))
    }

    public func cacheUsage(window: TimeInterval, now: TimeInterval, catalog: CacheCatalog) -> [CacheUsage] {
        CacheUsage.report(sizes: bucketHistory, window: window, now: now, catalog: catalog)
    }

    public func bestGrowthReport(now: TimeInterval) -> GrowthReport {
        noted(GrowthReport.best(now: now, sizes: bucketHistory, disk: diskHistory))
    }

    /// `report` marked with whether folder measuring was keeping up well enough to explain it.
    public func noted(_ report: GrowthReport) -> GrowthReport {
        var report = report
        report.unmeasured = behind
        return report
    }

    /// Free space over the last `window` seconds, for a sparkline.
    public func diskHistory(window: TimeInterval) -> [DiskSample] {
        guard let last = diskHistory.last else { return [] }
        return diskHistory.filter { $0.time >= last.time - window }
    }

    /// The apps an alert and the menu list, largest first.
    public static let shownAppCount = 5

    public func shownApps() -> [AlertApp] {
        let growth = appGrowth()
        return (latestApps?.groups ?? []).prefix(Self.shownAppCount).map {
            AlertApp(group: $0, growth: growth[$0.key], origin: origins[$0.key])
        }
    }

    /// The alert that would describe memory right now, whether or not the detector is thrashing.
    public func currentThrashingAlert(now: TimeInterval, reminder: Bool = false) -> ThrashingAlert {
        let apps = shownApps()
        return ThrashingAlert(
            time: now,
            episodeStart: thrashing.episodeStart ?? now,
            pressure: latestMemory?.pressure ?? .normal,
            swapRate: thrashing.averageSwapRate,
            physicalBytes: latestMemory?.physicalBytes ?? 0,
            apps: apps,
            topAppQuittable: apps.first.map { isQuittable($0.group) } ?? false,
            isReminder: reminder
        )
    }

    /// The disk alert reasons that hold for the latest forecast, strongest first, without the detector's 30-minute
    /// clear hold. The menu shows these so its status agrees with the free space and forecast beside it.
    public var currentDiskReasons: [DiskAlertReason] {
        guard let forecast = latestForecast else { return [] }
        let reasons = disk.reasons(for: forecast)
        return isDiskCritical ? [.critical] + reasons : reasons
    }

    private var isDiskCritical: Bool {
        guard let sample = latestDisk else { return false }
        return settings.disk.isCritical(availableBytes: sample.availableBytes, totalBytes: sample.totalBytes)
    }

    /// The alert that would describe the disk right now, if there is a forecast.
    public func currentDiskAlert(now: TimeInterval, reason: DiskAlertReason? = nil) -> DiskAlert? {
        guard let forecast = latestForecast else { return nil }
        return DiskAlert(
            time: now,
            reason: reason ?? currentDiskReasons.first ?? .floor,
            forecast: forecast,
            importantAvailableBytes: latestDisk?.importantAvailableBytes,
            growth: bestGrowthReport(now: now),
            snapshotCount: snapshotCount
        )
    }

    // MARK: Policy

    private mutating func thrashingAlerts(now: TimeInterval) -> [Alert] {
        guard thrashing.state == .thrashing, !isSnoozed(.thrashing, at: now) else { return [] }
        let topKey = latestApps?.groups.first?.key
        let reminder: Bool
        if let notice = thrashingNotice {
            let elapsed = now - notice.time
            let offenderChanged = topKey != nil && topKey != notice.topKey
            // An episode stays open through its calm exit period, and the top app often changes then because the
            // app that caused it just quit. Only remind while the Mac is still swapping heavily.
            let stillHeavy =
                thrashing.averageSwapRate >= settings.thrashing.swapRate || latestMemory?.pressure == .critical
            guard
                stillHeavy,
                elapsed >= settings.thrashing.renotifyAfter
                    || (offenderChanged && elapsed >= settings.thrashing.offenderChangeGap)
            else { return [] }
            reminder = true
        } else {
            reminder = false
        }
        thrashingNotice = (now, topKey)
        return [.thrashing(currentThrashingAlert(now: now, reminder: reminder))]
    }

    private mutating func diskAlerts(forecast: DiskForecast) -> [Alert] {
        let now = forecast.time
        guard !isSnoozed(.disk, at: now) else { return [] }
        let ordinaryNotice = disk.reasons(for: forecast).first.flatMap {
            nextDiskNotice(reason: $0, forecast: forecast)
        }
        if isDiskCritical {
            guard let retry = criticalDisk.begin(at: now, thresholds: settings.disk),
                var alert = currentDiskAlert(now: now, reason: .critical)
            else { return [] }
            // The critical warning also covers any ordinary warning due on this sample.
            if let ordinaryNotice { diskNotice = ordinaryNotice }
            if retry { alert.retryingNotification = true }
            return [.disk(alert)]
        }
        guard let ordinaryNotice, let alert = currentDiskAlert(now: now, reason: ordinaryNotice.reason) else {
            return []
        }
        diskNotice = ordinaryNotice
        return [.disk(alert)]
    }

    private func nextDiskNotice(reason: DiskAlertReason, forecast: DiskForecast) -> DiskMemory? {
        if let notice = diskNotice {
            let escalated = reason > notice.reason
            let halved: Bool
            switch (notice.timeToFull, forecast.timeToFull) {
            // Days left halving to fewer days isn't news; an hour is.
            case (let before?, let now?): halved = now <= before / 2 && now < settings.disk.halvedHorizon
            case (nil, _?): halved = reason != .floor
            default: halved = false
            }
            let newFloor = reason == .floor && forecast.availableBytes <= notice.available / 2
            let fellAgain =
                notice.floorRearmed == true
                && forecast.availableBytes < settings.disk.floor(totalBytes: forecast.totalBytes)
            let gapPassed = forecast.time - notice.time >= settings.disk.renotifyGap
            guard escalated || ((halved || newFloor || fellAgain) && gapPassed) else { return nil }
        }
        return DiskMemory(
            time: forecast.time, reason: reason, timeToFull: forecast.timeToFull, available: forecast.availableBytes)
    }
}
