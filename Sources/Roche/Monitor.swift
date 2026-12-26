import Foundation
import RocheCore
import os

/// What the menu shows. Rebuilt after every sampling tick.
struct MonitorSnapshot: Sendable {
    var memory: MemorySample?
    var thrashingState: ThrashingState = .calm
    /// The menu's memory status, its headline, and the pressure and swap rate it came from. Every place that shows
    /// one of these reads it from here, so they change together.
    var memoryStatus: MemoryStatus = .calm
    var memoryHeadline = MemoryStatus.calm.headline(pressure: .normal)
    var recentSwapRate: Double = 0
    var swapWindowRate: Double = 0
    var apps: [AlertApp] = []
    var disk: DiskSample?
    var forecast: DiskForecast?
    var diskState: DiskState = .ok
    var diskReason: DiskAlertReason?
    /// The disk reasons that hold right now, for the menu's disk status.
    var diskReasons: [DiskAlertReason] = []
    var growth: GrowthReport?
    var caches: [CacheUsage] = []
    var snapshotCount: Int?
    var recentAlerts: [StoredAlert] = []
    var snoozedUntil: TimeInterval?
    var freeHistory: [DiskSample] = []
    var storageError: String?
    /// What the menu's note says is keeping Roche from seeing everything, the most serious first. Empty when healthy.
    var health: [HealthCheck] = []
    /// Whether the line the menu shows from `health` is about folder measuring.
    var notesFolderGrowth: Bool {
        switch health.first?.id {
        case .folderMeasurements, .sizingPause, .stuckFolders: true
        default: false
        }
    }

    var isAlerting: Bool { memoryStatus == .thrashing || !diskReasons.isEmpty }
}

/// Owns the samplers, the database and the engine, and runs them on timers off the main actor.
actor Monitor {
    private let log = Logger(subsystem: Roche.logSubsystem, category: "monitor")
    private let memorySampler = DarwinMemorySampler()
    private let processSampler = DarwinProcessSampler()
    private let diskSampler = VolumeDiskSampler()
    private let schedule = SamplingSchedule()
    private let store: Store?
    private var engine: MonitorEngine
    private var previousReading: MemoryReading?
    private var lastAppSample: TimeInterval?
    private var lastStoredAppSample: TimeInterval = 0
    /// The processes behind the latest app sample, for working out where its command-line groups came from.
    private var lastProcesses: [ProcessRecord] = []
    private var originResolver = OriginResolver()
    /// When the app sample whose origins the engine has was taken.
    private var originsSample: TimeInterval?
    private var menuOpen = false
    private var lastDiskSample: TimeInterval?
    private var lastPrune: TimeInterval = 0
    private var pending = SampleBatch()
    private var lastFlush: TimeInterval = 0
    private var persistedStates: [String: String] = [:]
    private var persistedCriticalDiskMemory: MonitorEngine.CriticalDiskMemory?
    private var timers: [DispatchSourceTimer] = []
    private var pressureSource: DispatchSourceMemoryPressure?
    private var storageError: String?
    private var recentAlerts: [StoredAlert] = []
    /// The menu's 3-hour growth report, rebuilt when new folder sizes arrive or a minute has passed.
    private var cachedGrowth: (time: TimeInterval, report: GrowthReport, caches: [CacheUsage])?
    private var cacheCatalog = CacheCatalog(access: FolderAccess(fullDiskAccess: false))
    /// Whether history writes are paused because the disk is nearly full; see `flush`.
    private var historyPaused = false
    private let startedAt = Date().timeIntervalSince1970
    /// What only the running app knows about its health, saved when it changes so `rochectl doctor` can read it.
    private var appHealth = AppHealthState()
    private var savedHealth: AppHealthState?
    private var setAsideFolders = 0

    private let onSnapshot: @Sendable (MonitorSnapshot) async -> Void
    private let onAlert: @Sendable (Alert) async -> Bool
    private let heartbeat: Heartbeat

    init(
        settings: RocheSettings, heartbeat: Heartbeat, isQuittable: @escaping @Sendable (AppGroup) -> Bool,
        onSnapshot: @escaping @Sendable (MonitorSnapshot) async -> Void,
        onAlert: @escaping @Sendable (Alert) async -> Bool
    ) {
        var engine = MonitorEngine(settings: settings)
        engine.isQuittable = isQuittable
        self.engine = engine
        self.onSnapshot = onSnapshot
        self.onAlert = onAlert
        self.heartbeat = heartbeat
        do {
            store = try Store()
        } catch {
            store = nil
            storageError = "Roche can't open its database: \(error)"
            Logger(subsystem: Roche.logSubsystem, category: "monitor").error("store open failed: \(error)")
        }
    }

    // MARK: Lifecycle

    func start() async {
        await seedFromHistory()
        let queue = DispatchQueue(label: "me.jacksonferguson.roche.monitor", qos: .utility)
        timers = [
            makeTimer(queue: queue, interval: schedule.memoryInterval, leeway: .seconds(1)) { await $0.memoryTick() },
            makeTimer(queue: queue, interval: schedule.diskInterval, leeway: .seconds(10)) { await $0.diskTick() },
        ]
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        source.setEventHandler { [weak self] in
            Task { await self?.memoryTick() }
        }
        source.resume()
        pressureSource = source
        await memoryTick()
        await diskTick()
    }

    func stop() async {
        timers.forEach { $0.cancel() }
        timers.removeAll()
        pressureSource?.cancel()
        await flush(force: true)
    }

    private nonisolated func makeTimer(
        queue: DispatchQueue, interval: TimeInterval, leeway: DispatchTimeInterval,
        _ action: @escaping @Sendable (Monitor) async -> Void
    ) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await action(self) }
        }
        timer.resume()
        return timer
    }

    private func seedFromHistory() async {
        guard let store else { return }
        let now = Date().timeIntervalSince1970
        do {
            let apps = try await store.appSamples(since: now - 75 * 60)
            let disk = try await store.diskSamples(since: now - 25 * 3600)
            let buckets =
                try await store.latestBucketSizes(before: now - 25 * 3600)
                + store.bucketSizes(since: now - 25 * 3600)
            let snapshots = try await store.latestSnapshotCount()?.count
            let memory = try await store.memorySamples(since: now - engine.forecaster.longWindow - 5 * 60)
            engine.seed(apps: apps, disk: disk, buckets: buckets, snapshots: snapshots, memory: memory)
            if let json = try await store.state("disk.notice"), !json.isEmpty,
                let memory = try? JSONDecoder().decode(MonitorEngine.DiskMemory.self, from: Data(json.utf8))
            {
                engine.restore(memory, now: now)
            }
            if let json = try await store.state("disk.criticalNotice"),
                let memory = try? JSONDecoder().decode(MonitorEngine.CriticalDiskMemory.self, from: Data(json.utf8))
            {
                persistedCriticalDiskMemory = memory
                engine.restoreCriticalDisk(memory, now: now)
            }
            if let snooze = try await store.state("snooze.until").flatMap(Double.init), snooze > now {
                engine.snoozeAll(until: snooze)
            }
            recentAlerts = try await store.alerts(since: now - 86_400, limit: 20)
        } catch {
            log.error("seed failed: \(error)")
        }
    }

    // MARK: Ticks

    private func memoryTick() async {
        defer { heartbeat.beat(.sampling) }
        do {
            let reading = try memorySampler.read()
            defer { previousReading = reading }
            // A pressure event can arrive right after a timer tick; skip readings too close to compute rates.
            guard let previous = previousReading, reading.time - previous.time >= 1,
                let sample = MemorySample(from: previous, to: reading)
            else { return }
            pending.memory.append(sample)
            // This sample can raise an alert about the apps already measured.
            if reading.pressure > .normal { resolveOrigins() }
            var alerts = engine.ingest(sample)
            if schedule.appsDue(now: reading.time, last: lastAppSample, pressure: reading.pressure) {
                alerts += sampleApps(at: reading.time)
            }
            await handle(alerts)
            await flush(force: false)
            await publish()
        } catch {
            log.error("memory sample failed: \(error)")
        }
    }

    private func sampleApps(at time: TimeInterval) -> [Alert] {
        let (processes, skipped) = processSampler.read()
        let apps = AppSample(
            time: time, groups: AppGrouping.topGroups(processes, limit: 20), skippedProcesses: skipped)
        lastAppSample = time
        lastProcesses = processes
        // Set before the engine sees the sample, which can raise an alert at once.
        engine.origins = [:]
        originsSample = nil
        if originsNeeded { resolveOrigins(for: apps) }
        // Detection uses every sample; history only needs one a minute for 15- and 60-minute growth, which keeps
        // 14 days of app samples near 12 MB even when pressure stays elevated for days.
        if time - lastStoredAppSample >= schedule.appInterval - 1 {
            lastStoredAppSample = time
            pending.apps.append(apps)
        }
        return engine.ingest(apps)
    }

    /// Origins are only looked up when something is about to show them: the menu, or an alert while memory is short.
    private var originsNeeded: Bool {
        menuOpen || engine.thrashing.state != .calm || (engine.latestMemory?.pressure ?? .normal) > .normal
    }

    /// Looks up where the command-line groups on show came from, once per app sample. `apps` is the sample about to
    /// go to the engine; without it, the one it already has.
    private func resolveOrigins(for apps: AppSample? = nil) {
        guard let apps = apps ?? engine.latestApps, apps.time == lastAppSample, originsSample != apps.time else {
            return
        }
        originsSample = apps.time
        engine.origins = originResolver.origins(
            for: Array(apps.groups.prefix(MonitorEngine.shownAppCount)), processes: lastProcesses,
            fullDiskAccess: appHealth.fullDiskAccess ?? false)
    }

    func setMenuOpen(_ open: Bool) async {
        menuOpen = open
        guard open else { return }
        resolveOrigins()
        await publish()
    }

    /// Measures apps now instead of at the next scheduled sample, when an app quits or the menu opens, so the list
    /// doesn't show memory an app has already given back. At most once every few seconds.
    func refreshApps() async {
        let now = Date().timeIntervalSince1970
        guard now - (lastAppSample ?? 0) >= schedule.minimumAppRefresh else { return }
        log.debug("apps refreshed on demand")
        await handle(sampleApps(at: now))
        await publish()
    }

    private func diskTick() async {
        defer { heartbeat.beat(.sampling) }
        do {
            let sample = try diskSampler.read()
            lastDiskSample = sample.time
            pending.disk.append(sample)
            await handle(engine.ingest(sample))
            await persistCriticalDiskNotice()
            await flush(force: false)
            await pruneIfDue(now: sample.time)
            await publish()
        } catch {
            log.error("disk sample failed: \(error)")
        }
    }

    func setCacheCatalog(_ catalog: CacheCatalog) {
        cacheCatalog = catalog
        cachedGrowth = nil
    }

    /// Bucket sizes and snapshot counts arrive from the attribution side.
    func record(bucketSizes: [BucketSize], events: [BucketEventCount], snapshots: SnapshotCount?) async {
        engine.ingest(bucketSizes)
        if !bucketSizes.isEmpty { cachedGrowth = nil }
        if let snapshots { engine.ingest(snapshots) }
        pending.bucketSizes += bucketSizes
        pending.bucketEvents += events
        if let snapshots { pending.snapshots.append(snapshots) }
    }

    private func handle(_ alerts: [Alert]) async {
        for alert in alerts {
            let accepted = await onAlert(alert)
            engine.completeNotification(for: alert, accepted: accepted)
            if case .disk(let disk) = alert, disk.retryingNotification == true { continue }
            await save(alert)
        }
    }

    private func persistCriticalDiskNotice() async {
        guard let store else { return }
        let previous = persistedCriticalDiskMemory
        let memory = engine.criticalDiskMemory
        guard memory != previous else { return }
        persistedCriticalDiskMemory = memory
        do {
            let value =
                try memory.map {
                    String(decoding: try JSONEncoder().encode($0), as: UTF8.self)
                } ?? ""
            try await store.setState("disk.criticalNotice", value)
        } catch {
            if persistedCriticalDiskMemory == memory { persistedCriticalDiskMemory = previous }
            log.error("saving critical disk notice failed: \(error)")
        }
    }

    func save(_ alert: Alert) async {
        guard let store else { return }
        let message = MessageWriter().message(for: alert)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let payload = String(decoding: try encoder.encode(alert), as: UTF8.self)
            try await store.recordAlert(
                time: alert.time, kind: alert.kind.rawValue, title: message.title, body: message.body,
                payload: payload)
            recentAlerts = try await store.alerts(since: Date().timeIntervalSince1970 - 86_400, limit: 20)
        } catch {
            log.error("saving alert failed: \(error)")
        }
    }

    private func flush(force: Bool) async {
        guard let store else { return }
        let now = Date().timeIntervalSince1970
        guard force || now - lastFlush >= 60 else { return }
        lastFlush = now
        let batch = pending
        pending = SampleBatch()
        let free = engine.latestDisk?.availableBytes ?? .max
        if (free < Health.historyFloorBytes) != historyPaused {
            historyPaused = free < Health.historyFloorBytes
            log.notice(
                "history writes \(self.historyPaused ? "paused: under 1 GB free" : "resumed", privacy: .public)")
        }
        appHealth.historyPaused = historyPaused
        await saveHealth()
        do {
            // Alerts and detector state are still saved; only the sample history waits for space.
            if !historyPaused { try await store.write(batch) }
            let notice = engine.diskMemory.flatMap { try? JSONEncoder().encode($0) }
            let states = [
                "thrashing.state": engine.thrashing.state.rawValue,
                "disk.state": engine.disk.state.rawValue + (engine.disk.reason.map { " (\($0.rawValue))" } ?? ""),
                "disk.notice": notice.map { String(decoding: $0, as: UTF8.self) } ?? "",
            ]
            for (key, value) in states where persistedStates[key] != value {
                try await store.setState(key, value)
                persistedStates[key] = value
            }
            storageError = nil
        } catch {
            storageError = "Roche couldn't save its history: \(error)"
            log.error("flush failed: \(error)")
        }
    }

    private func pruneIfDue(now: TimeInterval) async {
        guard let store, now - lastPrune >= 3600 else { return }
        lastPrune = now
        do {
            let report = try await store.prune(now: now)
            try await store.optimize()
            log.info("pruned \(report.rowsDeleted) rows, rolled up \(report.hoursRolledUp) hours")
        } catch {
            log.error("prune failed: \(error)")
        }
    }

    // MARK: Health

    func setSizing(_ sizing: SizingState, setAside: Int) async {
        appHealth.sizing = sizing
        setAsideFolders = setAside
        engine.behind = sizing.backlog?.since != nil
        await saveHealth()
    }

    func setFullDiskAccess(_ granted: Bool) async {
        appHealth.fullDiskAccess = granted
        await saveHealth()
    }

    func setNotificationsAllowed(_ allowed: Bool) async {
        appHealth.notificationsAllowed = allowed
        await saveHealth()
    }

    private func saveHealth() async {
        guard let store, appHealth != savedHealth else { return }
        let health = appHealth
        savedHealth = health
        do {
            let value = String(decoding: try JSONEncoder().encode(health), as: UTF8.self)
            try await store.setState(AppHealthState.stateKey, value)
        } catch {
            if savedHealth == health { savedHealth = nil }
            log.error("saving health failed: \(error)")
        }
    }

    private func healthNotes(now: TimeInterval) -> [HealthCheck] {
        let input = HealthInput(
            now: now, app: .running(since: startedAt), lastWake: SystemState.lastWake(),
            lastMemorySample: engine.latestMemory?.time, lastDiskSample: engine.latestDisk?.time,
            diskAvailableBytes: engine.latestDisk?.availableBytes, lastMeasurement: engine.lastMeasured,
            state: appHealth, setAsideFolders: setAsideFolders,
            // The database itself is `rochectl doctor`'s job, and `storageError` covers it here.
            database: DatabaseHealth(exists: true))
        return Health.evaluate(input).menuAttention
    }

    private func publish() async {
        await onSnapshot(snapshot())
    }

    func snapshot() -> MonitorSnapshot {
        let now = Date().timeIntervalSince1970
        let report: GrowthReport
        let caches: [CacheUsage]
        if let cachedGrowth, now - cachedGrowth.time < 60 {
            report = cachedGrowth.report
            caches = cachedGrowth.caches
        } else {
            report = engine.growthReport(window: 3 * 3600, now: now)
            caches = engine.cacheUsage(window: 3 * 3600, now: now, catalog: cacheCatalog)
            cachedGrowth = (now, report, caches)
        }
        return MonitorSnapshot(
            memory: engine.latestMemory,
            thrashingState: engine.thrashing.state,
            memoryStatus: engine.thrashing.status,
            memoryHeadline: engine.thrashing.status.headline(pressure: engine.thrashing.latestPressure),
            recentSwapRate: engine.thrashing.recentSwapRate,
            swapWindowRate: engine.thrashing.averageSwapRate,
            apps: engine.shownApps(),
            disk: engine.latestDisk,
            forecast: engine.latestForecast,
            diskState: engine.disk.state,
            diskReason: engine.disk.reason,
            diskReasons: engine.currentDiskReasons,
            growth: engine.noted(report),
            caches: caches,
            snapshotCount: engine.snapshotCount,
            recentAlerts: recentAlerts,
            snoozedUntil: engine.snoozedUntil.values.max().flatMap { $0 > now ? $0 : nil },
            freeHistory: engine.diskHistory(window: 6 * 3600),
            storageError: storageError,
            health: healthNotes(now: now)
        )
    }

    // MARK: State shared with the attributor

    func state(_ key: String) async -> String? {
        try? await store?.state(key)
    }

    func setState(_ key: String, _ value: String) async {
        try? await store?.setState(key, value)
    }

    func latestBucketSizes() async -> [BucketSize] {
        (try? await store?.latestBucketSizes()) ?? []
    }

    func bucketEvents(since: TimeInterval) async -> [BucketEventCount] {
        (try? await store?.bucketEvents(since: since)) ?? []
    }

    // MARK: Commands from the UI

    func update(settings: RocheSettings) async {
        engine.settings = settings
        await publish()
    }

    func snooze(_ kind: AlertKind?, for duration: TimeInterval) async {
        let until = Date().timeIntervalSince1970 + duration
        if let kind {
            engine.snooze(kind, until: until)
        } else {
            engine.snoozeAll(until: until)
            try? await store?.setState("snooze.until", String(until))
        }
        await publish()
    }

    func endSnooze() async {
        engine.endSnooze()
        try? await store?.setState("snooze.until", "0")
        await publish()
    }

    /// Alerts describing the current state, for the Settings test button.
    func testAlerts() -> [Alert] {
        let now = Date().timeIntervalSince1970
        resolveOrigins()
        var alerts: [Alert] = [.thrashing(engine.currentThrashingAlert(now: now))]
        if let disk = engine.currentDiskAlert(now: now) { alerts.append(.disk(disk)) }
        return alerts
    }
}
