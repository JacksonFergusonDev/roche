import Foundation
import RocheCore
import os

/// Works out which folders are growing: folds FSEvents into buckets and sizes due buckets within a time budget once
/// a minute, plus watchlist folders and the local snapshot count hourly. Results go to the `Monitor`.
actor Attributor {
    private let log = Logger(subsystem: Roche.logSubsystem, category: "attribution")
    private let monitor: Monitor
    private let events = FSEventStreamSource()
    private var bucketing = Bucketing()
    private var tracker = BucketTracker()
    /// Walks in progress. Each pass shares its budget between them, so small folders finish in their first slice
    /// while a large one (tens of seconds) progresses across many passes.
    private var walks: [SizingWalk] = []
    private let maximumWalks = 8
    private var timer: DispatchSourceTimer?
    private var lastSnapshotCount: TimeInterval = 0
    private var lastEventID: UInt64?
    private var savedEventID: UInt64?
    private var brewCache: String?
    private var watchlist: [String] = []
    /// Seconds of sizing work allowed per one-minute pass.
    private let budget: Duration = .milliseconds(250)

    init(monitor: Monitor) {
        self.monitor = monitor
    }

    func start(settings: RocheSettings) async {
        brewCache = Watchlist.resolveBrewCache()
        apply(settings)
        // Drop buckets recorded before their folders were ignored (cloud storage, other volumes).
        let watched = Set(watchlist)
        func kept(_ path: String) -> Bool { watched.contains(path) || !bucketing.isIgnored(path) }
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
        watchlist = Watchlist.expand(settings.watchlist, brewCache: brewCache)
        tracker.setWatchlist(watchlist)
        tracker.alwaysHourly = watchlist.filter { $0.hasSuffix("/Library/Containers/com.docker.docker") }
    }

    private func receive(_ batch: FileEventBatch) {
        var counts: [String: Int] = [:]
        for path in batch.paths {
            if let bucket = bucketing.bucket(for: path) { counts[bucket, default: 0] += 1 }
        }
        if batch.mustRescan {
            // Events were dropped; treat every watchlist folder as changed.
            for path in watchlist { counts[path, default: 0] += 1 }
        }
        tracker.record(events: counts)
        lastEventID = max(lastEventID ?? 0, batch.lastEventID)
    }

    private func pass() async {
        let now = Date().timeIntervalSince1970
        let hour = (now / 3600).rounded(.down) * 3600
        let events = tracker.takePendingEvents().map { BucketEventCount(hour: hour, path: $0.key, events: $0.value) }

        var sizes: [BucketSize] = []
        if PowerState.isLowBattery() {
            log.info("low battery: skipping sizing")
        } else {
            sizes = sizeDue(now: now)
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
    }

    /// Sizes due buckets within the pass budget. Folders known to size in under a second go first and skip the walk
    /// slots; the rest share the remaining budget round-robin across up to `maximumWalks` walks, so a first-time walk of
    /// a huge folder progresses over many passes without holding up small ones.
    private func sizeDue(now: TimeInterval) -> [BucketSize] {
        let clock = ContinuousClock()
        let deadline = clock.now + budget
        var results: [BucketSize] = []
        let walking = Set(walks.map(\.path))
        let due = tracker.due(now: now).filter { !walking.contains($0) }
        let entries = tracker.entries
        let quick = due.filter { entries[$0].map { $0.lastSized != nil && $0.lastElapsed < 1 } ?? false }

        for path in quick {
            guard clock.now < deadline else { break }
            var walk = SizingWalk(path: path)
            // One that runs out of budget is sized again next pass.
            if walk.run(until: deadline) { results.append(finish(walk, now: now)) }
        }

        // Round-robin over the walk slots, refilling a slot as soon as its walk finishes, until the budget is spent.
        let quickSet = Set(quick)
        var queue = due.filter { !quickSet.contains($0) }
        var active = walks
        while clock.now < deadline {
            while active.count < maximumWalks, !queue.isEmpty { active.append(SizingWalk(path: queue.removeFirst())) }
            guard !active.isEmpty else { break }
            var unfinished: [SizingWalk] = []
            for (index, var walk) in active.enumerated() {
                let left = deadline - clock.now
                if left > .zero, walk.run(until: clock.now + left / (active.count - index)) {
                    results.append(finish(walk, now: now))
                } else {
                    unfinished.append(walk)
                }
            }
            // Every walk used its whole slice, so the budget is gone.
            if unfinished.count == active.count { active = unfinished; break }
            active = unfinished
        }
        walks = active
        log.debug(
            "pass: \(due.count) due (first \(due.first ?? "-", privacy: .public)), \(quick.count) quick, \(results.count) sized, \(active.count) walks open"
        )
        return results
    }

    private func finish(_ walk: SizingWalk, now: TimeInterval) -> BucketSize {
        let result = walk.result
        tracker.sized(result.path, at: now, elapsed: result.elapsed)
        return BucketSize(time: now, path: result.path, bytes: result.bytes, status: result.status)
    }

    private func saveEventID() async {
        guard let id = lastEventID, id != savedEventID else { return }
        savedEventID = id
        await monitor.setState("fsevents.lastEventID", String(id))
    }
}
