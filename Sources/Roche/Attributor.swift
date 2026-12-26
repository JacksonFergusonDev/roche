import Foundation
import RocheCore
import os

/// Works out which folders are growing: folds FSEvents into buckets and sizes due buckets within a time budget once
/// a minute, plus watchlist folders and the local snapshot count hourly. Results go to the `Monitor`.
actor Attributor {
    private let log = Logger(subsystem: Roche.logSubsystem, category: "attribution")
    private let monitor: Monitor
    private let heartbeat: Heartbeat
    private let events = FSEventStreamSource()
    private var bucketing = Bucketing()
    private var tracker = BucketTracker()
    /// Walks in progress. Each pass shares its budget between them, so small folders finish in their first slice
    /// while a large one (tens of seconds) progresses across many passes.
    private var walks: [SizingWalk] = []
    private var deferredQuick = Set<String>()
    private let maximumWalks = 8
    private var timer: DispatchSourceTimer?
    private var lastSnapshotCount: TimeInterval = 0
    private var lastEventID: UInt64?
    private var savedEventID: UInt64?
    private var brewCache: String?
    private var watchlist: [String] = []
    private var settings = RocheSettings()
    /// Whether Roche has Full Disk Access, checked every pass so granting it takes effect within a minute.
    private var access = FolderAccess.current()
    /// Seconds of sizing work allowed per one-minute pass.
    private let budget = SizingPass.budget
    /// How long a walk may sit in one directory before the watchdog abandons it. Real directories, even with hundreds
    /// of thousands of entries, take well under a second.
    private let stuckLimit: TimeInterval = 30
    /// Sizing stops after this many abandoned threads, since each one stays blocked until Roche quits.
    private let maximumAbandoned = 3
    private var abandoned = 0
    private var quarantine = SizingQuarantine()
    private var passRunning = false
    private var sizingState = SizingState()
    private let startedAt = Date().timeIntervalSince1970
    /// When a pass last measured or walked a folder.
    private var lastProgress: TimeInterval = 0

    init(monitor: Monitor, heartbeat: Heartbeat) {
        self.monitor = monitor
        self.heartbeat = heartbeat
    }

    func start(settings: RocheSettings) async {
        brewCache = Watchlist.resolveBrewCache()
        apply(settings)
        await monitor.setCacheCatalog(CacheCatalog(access: access, brewCache: brewCache))
        // Drop buckets recorded before their folders were ignored (cloud storage, other volumes).
        let watched = Set(watchlist)
        func kept(_ path: String) -> Bool { watched.contains(path) || !bucketing.isIgnored(path) }
        if let saved = await monitor.state("sizing.quarantine"),
            let decoded = try? JSONDecoder().decode(SizingQuarantine.self, from: Data(saved.utf8))
        {
            quarantine = decoded
        }
        await monitor.setFullDiskAccess(access.fullDiskAccess)
        await reportSizing(pause: sizingPause())
        tracker.restore(
            await monitor.latestBucketSizes().filter { kept($0.path) },
            events: await monitor.bucketEvents(since: Date().timeIntervalSince1970 - 25 * 3600).filter { kept($0.path) }
        )

        // Resume FSEvents from the saved event ID when the volume's event database is the same one.
        let uuid = FSEventStreamSource.volumeUUID()
        let savedUUID = await monitor.state("fsevents.uuid")
        let savedID = await monitor.state("fsevents.lastEventID").flatMap(UInt64.init)
        let since = uuid != nil && uuid == savedUUID ? savedID : nil
        if let uuid { await monitor.setState("fsevents.uuid", uuid) }
        let started = events.start(since: since) { [weak self] batch in
            Task { await self?.receive(batch) }
        }
        log.info("FSEvents started=\(started) resuming=\(since != nil)")
        log.info(
            "Full Disk Access \(self.access.fullDiskAccess ? "granted" : "not granted", privacy: .public) at launch")

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 20, repeating: 60, leeway: .seconds(15))
        timer.setEventHandler { [weak self] in
            Task { await self?.pass() }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() async {
        timer?.cancel()
        events.stop()
        await saveEventID()
    }

    func apply(_ settings: RocheSettings) {
        self.settings = settings
        // Expanding a `*` lists a folder, so don't expand inside folders that would prompt.
        let access = access
        watchlist = Watchlist.expand(settings.watchlist, brewCache: brewCache) { path in
            access.wouldPrompt(path) ? [] : Watchlist.subdirectories(path)
        }
        tracker.setWatchlist(watchlist)
        let catalog = CacheCatalog(access: access, brewCache: brewCache)
        tracker.priorityWatchlist = Set(
            watchlist.filter { catalog.guidance(for: $0, includeCargoTargets: false) != nil })
        tracker.alwaysHourly = watchlist.filter { CacheCatalog.isContainerStorage($0, home: access.home) }
    }

    private func receive(_ batch: FileEventBatch) {
        let catalog = CacheCatalog(access: access)
        var counts = bucketing.counts(of: batch.paths, isCargoTarget: catalog.isCargoTarget)
        if batch.mustRescan {
            // Events were dropped; treat every watchlist folder as changed.
            for path in watchlist { counts[path, default: 0] += 1 }
        }
        tracker.record(events: counts)
        lastEventID = max(lastEventID ?? 0, batch.lastEventID)
    }

    private func pass() async {
        // A pass waits on the sizing thread; don't start another meanwhile.
        guard !passRunning else { return }
        passRunning = true
        defer { passRunning = false }
        let now = Date().timeIntervalSince1970
        let latest = FolderAccess.current()
        if latest != access {
            access = latest
            log.info("Full Disk Access \(latest.fullDiskAccess ? "granted" : "not granted")")
            apply(settings)
            await monitor.setCacheCatalog(CacheCatalog(access: access, brewCache: brewCache))
            await monitor.setFullDiskAccess(access.fullDiskAccess)
        }
        let hour = (now / 3600).rounded(.down) * 3600
        let events = tracker.takePendingEvents().map { BucketEventCount(hour: hour, path: $0.key, events: $0.value) }

        var sizes: [BucketSize] = []
        let pause = sizingPause()
        await reportSizing(pause: pause)
        if let pause {
            log.info("skipping sizing: \(pause.reason, privacy: .public)")
        } else {
            sizes = await sizeDue(now: now)
            // A walk may have got stuck just now.
            await reportSizing(pause: nil)
        }

        var snapshots: SnapshotCount?
        if now - lastSnapshotCount >= 3600, let count = LocalSnapshots.count() {
            lastSnapshotCount = now
            snapshots = SnapshotCount(time: now, count: count)
        }
        if !sizes.isEmpty || !events.isEmpty || snapshots != nil {
            await monitor.record(bucketSizes: sizes, events: events, snapshots: snapshots)
        }
        await saveEventID()
        heartbeat.beat(.attribution)
    }

    /// Why folder sizing should wait this pass, if it should: it's optional work, so it gives way to the battery, the
    /// Mac's temperature and Roche's own CPU budget.
    private func sizingPause() -> SizingPause? {
        if heartbeat.optionalWorkPaused() { return .cpu }
        if PowerState.isLowBattery() { return .lowBattery }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return .lowPowerMode }
        if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { return .heat }
        return nil
    }

    private func reportSizing(pause: SizingPause?) async {
        let now = Date().timeIntervalSince1970
        let behind = tracker.isBehind(now: now, awakeSince: max(startedAt, SystemState.lastWake() ?? 0)) {
            quarantine.covers($0) || access.wouldPrompt($0)
        }
        // Both stay put while nothing changes, so the state is rarely written.
        sizingState.backlog = Backlog(
            since: behind ? sizingState.backlog?.since ?? now : nil,
            progressing: behind && now - lastProgress <= 10 * 60)
        sizingState.pause = pause
        sizingState.stuckWalks = abandoned
        sizingState.stopped = abandoned >= maximumAbandoned
        await monitor.setSizing(sizingState, setAside: quarantine.paths.count)
    }

    /// Sizes due buckets within the pass budget. `SizingPass` shares it between folders never measured and folders
    /// measured before, and walks of huge folders progress across many passes.
    private func sizeDue(now: TimeInterval) async -> [BucketSize] {
        if quarantine.expire(now: now) { await saveQuarantine() }
        guard abandoned < maximumAbandoned else { return [] }
        let due = tracker.due(now: now).filter { !quarantine.covers($0) && !access.wouldPrompt($0) }
        let entries = tracker.entries
        deferredQuick.formIntersection(entries.keys)
        let plan = SizingPlan(
            due: due, walking: walks.map(\.path), entries: entries, budget: budget, deferredQuick: deferredQuick,
            now: now)

        let progress = SizingProgress()
        let (active, passBudget, maximumWalks, skipping, limit, heartbeat) = (
            walks, budget, maximumWalks, quarantine.paths.union(access.skipped), stuckLimit, heartbeat
        )
        let outcome = await Watchdog.run(
            name: "Roche sizing", isStuck: { progress.stuck(longerThan: limit) != nil },
            work: {
                let active = active.map { walk in
                    var walk = walk
                    walk.skipping = skipping
                    return walk
                }
                return heartbeat.measuringSizing {
                    SizingPass.run(
                        plan: plan, active: active, budget: passBudget, maximumWalks: maximumWalks,
                        progress: progress
                    ) { path in
                        var walk = SizingWalk(path: path)
                        walk.skipping = skipping
                        return walk
                    }
                }
            })
        guard let outcome else {
            // The walks in progress went with the abandoned thread; their buckets are still due and start over.
            walks = []
            abandoned += 1
            if let path = progress.stuck(longerThan: limit) {
                quarantine.add(path, at: now)
                await saveQuarantine()
                log.fault(
                    "sizing stuck for \(Int(limit))s in \(path, privacy: .public); skipping it for a week (\(self.abandoned) abandoned)"
                )
            }
            if abandoned >= maximumAbandoned {
                log.fault("sizing stopped after \(self.abandoned) stuck walks; it resumes when Roche restarts")
            }
            return []
        }
        walks = outcome.unfinished
        if !walks.isEmpty || !outcome.finished.isEmpty { lastProgress = now }
        if let deferred = outcome.deferredQuick { deferredQuick.insert(deferred) }
        let results = outcome.finished.map { finish($0, now: now) }
        log.debug(
            "pass: \(due.count) due (first \(due.first ?? "-", privacy: .public)), \(plan.new.count) new, \(plan.quick.count) quick, \(results.count) sized, \(self.walks.count) walks open"
        )
        return results
    }

    private func saveQuarantine() async {
        guard let data = try? JSONEncoder().encode(quarantine) else { return }
        await monitor.setState("sizing.quarantine", String(decoding: data, as: UTF8.self))
    }

    private func finish(_ walk: SizingWalk, now: TimeInterval) -> BucketSize {
        let result = walk.result
        deferredQuick.remove(result.path)
        return tracker.record(result, at: now)
    }

    private func saveEventID() async {
        guard let id = lastEventID, id != savedEventID else { return }
        savedEventID = id
        await monitor.setState("fsevents.lastEventID", String(id))
    }
}
