import Foundation

/// Tracks which buckets changed and decides what to size next.
///
/// - A bucket with FSEvents activity since it was last sized is due again after `minimumInterval`, stretched for
///   buckets that are slow to size so each costs at most about `1 / costFactor` of a core.
/// - Watchlist folders with their own events follow the same rule, but are never left more than an hour. Without
///   events they are sized daily, except folders in `alwaysHourly` (disk images that grow without events).
/// - Events count toward their own bucket only. A watchlist folder like `~/Library/Caches` contains event buckets
///   (`~/Library/Caches/<app>`) that are sized on their own; marking the large parent as changed too would mean
///   re-walking it every hour. See engineering/decisions/attribution-cost.md.
public struct BucketTracker: Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var lastSized: TimeInterval?
        public var lastElapsed: TimeInterval = 0
        /// The size at the last measurement, zero when the folder was missing.
        /// Nil when unknown, such as a folder that couldn't be read at all.
        public var lastBytes: UInt64?
        /// The creation time of a folder that held nothing before Roche first measured it, while it's the same folder.
        public var created: TimeInterval?

        /// How long after its creation such a folder still counts as new, since it's probably still filling up.
        public static let youngFor: TimeInterval = 3 * 3600

        /// Never measured, or created so recently that one measurement says little about it.
        public func isNew(at now: TimeInterval) -> Bool {
            guard lastSized != nil, let created else { return lastSized == nil }
            return now - created < Self.youngFor
        }
        public var eventsSinceSized = 0
        /// When the folder first changed after it was last sized.
        public var changedSince: TimeInterval?
        public var isWatchlist = false
    }

    public var minimumInterval: TimeInterval = 5 * 60
    public var costFactor: Double = 1500
    public var watchlistInterval: TimeInterval = 3600
    public var quietWatchlistInterval: TimeInterval = 24 * 3600
    public var alwaysHourly: [String] = []
    /// Keep the baseline for these watched folders from waiting behind event backlogs.
    public var priorityWatchlist: Set<String> = []
    /// How many event-driven buckets to remember. Old quiet ones are forgotten first.
    public var capacity = 2000

    public private(set) var entries: [String: Entry] = [:]
    /// Event counts per bucket for the current hour, to be persisted.
    public private(set) var pendingEvents: [String: Int] = [:]

    public init() {}

    public mutating func setWatchlist(_ paths: [String]) {
        for key in entries.keys where entries[key]?.isWatchlist == true && !paths.contains(key) {
            entries[key]?.isWatchlist = false
        }
        for path in paths { entries[path, default: Entry()].isWatchlist = true }
    }

    /// Restores when each bucket was last sized, and which changed since, from the database. Event counts are stored
    /// per hour, so an hour that ended after the last sizing counts as a change (at worst one extra sizing).
    public mutating func restore(_ sizes: [BucketSize], events: [BucketEventCount] = []) {
        for size in sizes where entries[size.path]?.lastSized ?? 0 < size.time {
            entries[size.path, default: Entry()].lastSized = size.time
            // Rows from before sizing time was stored count as a second, so they aren't treated as quick until measured.
            entries[size.path]?.lastElapsed = size.elapsed ?? 1
            entries[size.path]?.lastBytes = Self.knownBytes(size.bytes, size.status)
            entries[size.path]?.created = size.created
        }
        for count in events where count.hour + 3600 > entries[count.path]?.lastSized ?? 0 {
            let changed = max(count.hour, entries[count.path]?.lastSized ?? 0)
            entries[count.path, default: Entry()].eventsSinceSized += count.events
            let earliest = min(entries[count.path]?.changedSince ?? changed, changed)
            entries[count.path]?.changedSince = earliest
        }
    }

    private static func knownBytes(_ bytes: UInt64, _ status: BucketStatus) -> UInt64? {
        if status == .missing { return 0 }
        // Nothing read of an unreadable folder says nothing about what's in it.
        return status == .unreadable && bytes == 0 ? nil : bytes
    }

    public mutating func record(events: [String: Int], at time: TimeInterval = Date().timeIntervalSince1970) {
        for (bucket, count) in events {
            if entries[bucket]?.changedSince == nil { entries[bucket, default: Entry()].changedSince = time }
            entries[bucket, default: Entry()].eventsSinceSized += count
            pendingEvents[bucket, default: 0] += count
        }
        if entries.count > capacity { trim() }
    }

    public mutating func takePendingEvents() -> [String: Int] {
        defer { pendingEvents.removeAll() }
        return pendingEvents
    }

    /// Records a finished walk and returns the row to store. The folder's creation time goes with it only when nothing
    /// was in the folder the last time Roche looked, or Roche never had: a first measurement by itself is no evidence
    /// of growth, and a folder deleted and recreated since it held something didn't necessarily start from nothing.
    /// Later measurements of the same folder keep it.
    public mutating func record(_ result: SizeResult, at time: TimeInterval) -> BucketSize {
        let entry = entries[result.path]
        let sawNothing = entry?.lastSized == nil || entry?.lastBytes == 0
        let sameFolder = entry?.created != nil && entry?.created == result.created
        let bytes = result.status == .missing ? 0 : result.bytes
        let created = (sawNothing || sameFolder) && result.status != .missing ? result.created : nil
        sized(result.path, at: time, elapsed: result.elapsed)
        entries[result.path]?.lastBytes = Self.knownBytes(bytes, result.status)
        entries[result.path]?.created = created
        return BucketSize(
            time: time, path: result.path, bytes: bytes, status: result.status, elapsed: result.elapsed,
            created: created)
    }

    public mutating func sized(_ path: String, at time: TimeInterval, elapsed: TimeInterval) {
        entries[path, default: Entry()].lastSized = time
        entries[path]?.lastElapsed = elapsed
        entries[path]?.eventsSinceSized = 0
        entries[path]?.changedSince = nil
    }

    /// How long a changed folder may wait, past when it was due, before it counts against Roche.
    public static let behindAfter: TimeInterval = 30 * 60
    /// Fewer waiting events than this say too little to matter.
    public static let behindEvents = 1000

    /// Whether measuring has fallen behind the changes: folders that have waited more than `behindAfter` past their
    /// turn hold at least `behindEvents` events and at least half of all pending ones. Time before `awakeSince` (the
    /// app's start or the last wake) doesn't count, and `excluding` leaves out folders Roche won't size at all.
    public func isBehind(
        now: TimeInterval, awakeSince: TimeInterval?, excluding: (String) -> Bool = { _ in false }
    ) -> Bool {
        var pending = 0
        var waiting = 0
        for (path, entry) in entries where entry.eventsSinceSized > 0 && !excluding(path) {
            pending += entry.eventsSinceSized
            guard var since = entry.changedSince else { continue }
            if let last = entry.lastSized { since = max(since, last + changedInterval(entry)) }
            if let awakeSince { since = max(since, awakeSince) }
            if now - since > Self.behindAfter { waiting += entry.eventsSinceSized }
        }
        return waiting >= Self.behindEvents && waiting >= pending - waiting
    }

    /// How long after sizing a changed folder is due again.
    private func changedInterval(_ entry: Entry) -> TimeInterval {
        let interval = max(minimumInterval, entry.lastElapsed * costFactor)
        return entry.isWatchlist ? min(watchlistInterval, interval) : interval
    }

    /// Buckets due for sizing at `now`, in priority order:
    /// 1. priority watchlist folders without a recent baseline;
    /// 2. always-hourly folders;
    /// 3. folders with changes;
    /// 4. never-sized or quiet watchlist folders.
    /// Within a tier, more events go first. Folders never sized and folders sized before are ranked together here;
    /// `SizingPass` keeps a share of each pass for both, so neither can crowd out the other.
    public func due(now: TimeInterval) -> [String] {
        entries.compactMap { path, entry -> (String, Int)? in
            let since = entry.lastSized.map { now - $0 } ?? .infinity
            let changed = entry.eventsSinceSized > 0
            let tier: Int
            if entry.isWatchlist, since >= quietWatchlistInterval, priorityWatchlist.contains(path) {
                tier = 4
            } else if alwaysHourly.contains(path) {
                tier = 3
            } else {
                tier = changed ? 2 : 1
            }
            let priority = tier * 1_000_000 + min(entry.eventsSinceSized, 999_999)

            if entry.isWatchlist {
                let interval: TimeInterval
                if changed {
                    interval = changedInterval(entry)
                } else {
                    interval = alwaysHourly.contains(path) ? watchlistInterval : quietWatchlistInterval
                }
                return since >= interval ? (path, priority) : nil
            }
            guard changed else { return nil }
            return since >= changedInterval(entry) ? (path, priority) : nil
        }
        .sorted { ($0.1, $1.0) > ($1.1, $0.0) }
        .map(\.0)
    }

    private mutating func trim() {
        let removable = entries.filter { !$0.value.isWatchlist }
            .sorted {
                ($0.value.eventsSinceSized, $0.value.lastSized ?? 0) < (
                    $1.value.eventsSinceSized, $1.value.lastSized ?? 0
                )
            }
        for (path, _) in removable.prefix(entries.count - capacity) { entries.removeValue(forKey: path) }
    }
}
