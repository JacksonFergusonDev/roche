import Foundation
import SQLite3

/// How long each kind of data is kept. SPEC.md's defaults.
public struct Retention: Sendable, Equatable {
    public var memorySamples: TimeInterval = 48 * 3600
    public var appSamples: TimeInterval = 14 * 86_400
    public var diskSamples: TimeInterval = 14 * 86_400
    public var bucketSizes: TimeInterval = 90 * 86_400
    public var rollups: TimeInterval = 365 * 86_400
    public var alerts: TimeInterval = 365 * 86_400

    public init() {}
}

/// Whether a directory could be sized.
public enum BucketStatus: Int, Codable, Sendable {
    case ok = 0
    /// Sizing hit EPERM somewhere inside (usually needs Full Disk Access). Bytes count only what was readable.
    case unreadable = 1
    /// The directory doesn't exist.
    case missing = 2
    /// The time budget ran out before the walk finished. Bytes are a lower bound.
    case partial = 3
}

public struct BucketSize: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var path: String
    public var bytes: UInt64
    public var status: BucketStatus
    /// Seconds of sizing this result took. Nil for rows written before it was recorded.
    public var elapsed: TimeInterval?
    /// The folder's creation time, kept only when Roche had seen nothing in it before this measurement: its first one,
    /// or the first after it was missing or empty. A folder created inside a report's window then grew from zero.
    public var created: TimeInterval?

    public init(
        time: TimeInterval, path: String, bytes: UInt64, status: BucketStatus, elapsed: TimeInterval? = nil,
        created: TimeInterval? = nil
    ) {
        self.time = time
        self.path = path
        self.bytes = bytes
        self.status = status
        self.elapsed = elapsed
        self.created = created
    }
}

public struct BucketEventCount: Codable, Sendable, Equatable {
    public var hour: TimeInterval
    public var path: String
    public var events: Int

    public init(hour: TimeInterval, path: String, events: Int) {
        self.hour = hour
        self.path = path
        self.events = events
    }
}

public struct SnapshotCount: Codable, Sendable, Equatable {
    public var time: TimeInterval
    public var count: Int

    public init(time: TimeInterval, count: Int) {
        self.time = time
        self.count = count
    }
}

/// An alert as stored: the text shown plus the typed payload as JSON.
public struct StoredAlert: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var time: TimeInterval
    public var kind: String
    public var title: String
    public var body: String
    public var payload: String

    public init(id: Int64, time: TimeInterval, kind: String, title: String, body: String, payload: String) {
        self.id = id
        self.time = time
        self.kind = kind
        self.title = title
        self.body = body
        self.payload = payload
    }
}

public struct HourlyRollup: Codable, Sendable, Equatable {
    public var hour: TimeInterval
    public var metric: String
    public var min: Double
    public var max: Double
    public var mean: Double
    public var samples: Int
}

/// Everything one sampling pass produced, written in a single transaction.
public struct SampleBatch: Sendable {
    public var memory: [MemorySample] = []
    public var apps: [AppSample] = []
    public var disk: [DiskSample] = []
    public var bucketSizes: [BucketSize] = []
    /// Event counts to add to the per-hour totals.
    public var bucketEvents: [BucketEventCount] = []
    public var snapshots: [SnapshotCount] = []

    public init(
        memory: [MemorySample] = [], apps: [AppSample] = [], disk: [DiskSample] = [],
        bucketSizes: [BucketSize] = [], bucketEvents: [BucketEventCount] = [], snapshots: [SnapshotCount] = []
    ) {
        self.memory = memory
        self.apps = apps
        self.disk = disk
        self.bucketSizes = bucketSizes
        self.bucketEvents = bucketEvents
        self.snapshots = snapshots
    }

    public var isEmpty: Bool {
        memory.isEmpty && apps.isEmpty && disk.isEmpty && bucketSizes.isEmpty && bucketEvents.isEmpty
            && snapshots.isEmpty
    }
}

public struct PruneReport: Codable, Sendable, Equatable {
    public var rowsDeleted: Int
    public var hoursRolledUp: Int
}

public enum StoreError: Error, CustomStringConvertible, Sendable {
    case newerSchema, olderSchema

    public var description: String {
        switch self {
        case .newerSchema: "This database was written by a newer version of Roche. Update rochectl."
        case .olderSchema: "This database is from an older version of Roche. Open the latest Roche to update it."
        }
    }
}

/// The Roche database. All access is serialized on this actor, off the main actor.
public actor Store {
    public nonisolated let url: URL
    private let database: SQLiteDatabase
    private var groupIDs: [String: (id: Int64, name: String, bundlePath: String?)] = [:]
    private var bucketIDs: [String: Int64] = [:]

    /// `~/Library/Application Support/Roche/roche.sqlite`.
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Roche", isDirectory: true)
            .appendingPathComponent("roche.sqlite")
    }

    public init(url: URL = Store.defaultURL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        self.url = url
        database = try SQLiteDatabase(path: url.path)
        try database.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON;")
        try Migrations.migrate(database)
    }

    /// Opens an existing database to look at it: nothing is created, migrated or written. Older schemas can be read;
    /// check `schemaVersion` for newer ones.
    public init(readingOnly url: URL) throws {
        self.url = url
        do {
            database = try Self.open(url.path, access: .readOnly)
        } catch let error as SQLiteError where error.code == SQLITE_CANTOPEN {
            // A WAL database without its sidecar files, such as a copy, can't be opened read only. It's safe to read
            // as it is only when there's no log that might hold newer data.
            let log = try? FileManager.default.attributesOfItem(atPath: url.path + "-wal")[.size] as? UInt64
            guard (log ?? 0) == 0 else { throw error }
            database = try Self.open(url.path, access: .immutable)
        }
    }

    /// Opens an existing database whose schema this build writes, to change its contents. It never migrates: that's
    /// the app's job.
    public init(maintaining url: URL) throws {
        self.url = url
        database = try Self.open(url.path, access: .readWrite)
        let version = database.userVersion
        if version > Migrations.all.count { throw StoreError.newerSchema }
        if version < Migrations.all.count { throw StoreError.olderSchema }
        try database.execute("PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON;")
    }

    /// The store `rochectl`'s read commands use: nil when nothing has been recorded in the file, and an error when a
    /// newer Roche wrote it.
    public static func forReading(_ url: URL) async throws -> Store? {
        let store = try Store(readingOnly: url)
        let version = await store.schemaVersion
        if version > latestSchemaVersion { throw StoreError.newerSchema }
        return version == 0 ? nil : store
    }

    private static func open(_ path: String, access: SQLiteDatabase.Access) throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(path: path, access: access)
        // Opening is lazy, so read something now to find a file that can't be read.
        try database.execute("SELECT count(*) FROM sqlite_master")
        return database
    }

    /// `elapsed` and `created` for a size query, NULL in a database from before they were added.
    private var sizeColumns: String {
        let version = database.userVersion
        return "\(version >= 2 ? "s.elapsed" : "NULL"), \(version >= 3 ? "s.created" : "NULL")"
    }

    public var schemaVersion: Int { database.userVersion }

    /// The schema version this build writes.
    public static var latestSchemaVersion: Int { Migrations.all.count }

    /// What `PRAGMA quick_check` finds wrong, empty when nothing. It reads the whole database, so only `rochectl`
    /// runs it.
    public func integrityProblems() throws -> [String] {
        let rows = try database.prepare("PRAGMA quick_check(10)").rows { $0.text(0) }
        return rows == ["ok"] ? [] : rows
    }

    public func latestMeasurementTime() throws -> TimeInterval? {
        try database.prepare("SELECT max(time) FROM bucket_sizes").first { $0.isNull(0) ? nil : $0.double(0) } ?? nil
    }

    /// File events counted in the hours that reach past `since`.
    public func eventCount(since: TimeInterval) throws -> Int {
        let statement = try database.prepare("SELECT total(events) FROM fsevent_buckets WHERE hour > ?")
        try statement.bind([.double(since - 3600)])
        return try statement.first { $0.int(0) } ?? 0
    }

    // MARK: Writing

    public func write(_ batch: SampleBatch) throws {
        guard !batch.isEmpty else { return }
        try database.transaction {
            if !batch.memory.isEmpty {
                let insert = try database.prepare(
                    "INSERT OR REPLACE INTO memory_samples VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
                for sample in batch.memory {
                    try insert.bind([
                        .double(sample.time), .int(sample.pressure.rawValue), .double(sample.swapInRate),
                        .double(sample.swapOutRate), .double(sample.compressionRate),
                        .double(sample.decompressionRate), .double(sample.pageInRate),
                        .uint(sample.compressorBytes), .uint(sample.swapUsedBytes), .uint(sample.physicalBytes),
                    ])
                    try insert.runToEnd()
                }
            }
            if !batch.apps.isEmpty {
                let time = try database.prepare("INSERT OR REPLACE INTO app_sample_times VALUES (?, ?)")
                let row = try database.prepare("INSERT OR REPLACE INTO app_memory_samples VALUES (?, ?, ?, ?, ?)")
                for sample in batch.apps {
                    try time.bind([.double(sample.time), .int(sample.skippedProcesses)])
                    try time.runToEnd()
                    for group in sample.groups {
                        try row.bind([
                            .double(sample.time), .int(try groupID(for: group)), .uint(group.footprintBytes),
                            .int(group.processCount), .int(Int(group.largestPID)),
                        ])
                        try row.runToEnd()
                    }
                }
            }
            if !batch.disk.isEmpty {
                let insert = try database.prepare("INSERT OR REPLACE INTO disk_samples VALUES (?, ?, ?, ?)")
                for sample in batch.disk {
                    try insert.bind([
                        .double(sample.time), .uint(sample.availableBytes), .uint(sample.importantAvailableBytes),
                        .uint(sample.totalBytes),
                    ])
                    try insert.runToEnd()
                }
            }
            if !batch.bucketSizes.isEmpty {
                let insert = try database.prepare(
                    """
                    INSERT OR REPLACE INTO bucket_sizes (time, bucket_id, bytes, status, elapsed, created)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """
                )
                for size in batch.bucketSizes {
                    try insert.bind([
                        .double(size.time), .int(try bucketID(for: size.path)), .uint(size.bytes),
                        .int(size.status.rawValue), size.elapsed.map(SQLiteValue.double) ?? .null,
                        size.created.map(SQLiteValue.double) ?? .null,
                    ])
                    try insert.runToEnd()
                }
            }
            if !batch.bucketEvents.isEmpty {
                let upsert = try database.prepare(
                    """
                    INSERT INTO fsevent_buckets VALUES (?, ?, ?)
                    ON CONFLICT (hour, bucket_id) DO UPDATE SET events = events + excluded.events
                    """)
                for count in batch.bucketEvents {
                    try upsert.bind([.double(count.hour), .int(try bucketID(for: count.path)), .int(count.events)])
                    try upsert.runToEnd()
                }
            }
            if !batch.snapshots.isEmpty {
                let insert = try database.prepare("INSERT OR REPLACE INTO snapshot_counts VALUES (?, ?)")
                for snapshot in batch.snapshots {
                    try insert.bind([.double(snapshot.time), .int(snapshot.count)])
                    try insert.runToEnd()
                }
            }
        }
    }

    @discardableResult
    public func recordAlert(time: TimeInterval, kind: String, title: String, body: String, payload: String) throws
        -> Int64
    {
        try database.run(
            "INSERT INTO alerts (time, kind, title, body, payload) VALUES (?, ?, ?, ?, ?)",
            [.double(time), .text(kind), .text(title), .text(body), .text(payload)])
        return database.lastInsertRowID
    }

    public func setState(_ key: String, _ value: String) throws {
        try database.run("INSERT OR REPLACE INTO state VALUES (?, ?)", [.text(key), .text(value)])
    }

    public func state(_ key: String) throws -> String? {
        let statement = try database.prepare("SELECT value FROM state WHERE key = ?")
        try statement.bind([.text(key)])
        return try statement.first { $0.text(0) }
    }

    public func allState() throws -> [String: String] {
        let rows = try database.prepare("SELECT key, value FROM state").rows { ($0.text(0), $0.text(1)) }
        return Dictionary(rows, uniquingKeysWith: { _, last in last })
    }

    private func groupID(for group: AppGroup) throws -> Int64 {
        if let cached = groupIDs[group.key], cached.name == group.name, cached.bundlePath == group.bundlePath {
            return cached.id
        }
        try database.run(
            """
            INSERT INTO app_groups (key, name, bundle_path) VALUES (?, ?, ?)
            ON CONFLICT (key) DO UPDATE SET name = excluded.name, bundle_path = excluded.bundle_path
            """, [.text(group.key), .text(group.name), .optionalText(group.bundlePath)])
        let lookup = try database.prepare("SELECT id FROM app_groups WHERE key = ?")
        try lookup.bind([.text(group.key)])
        guard let id = try lookup.first({ $0.int64(0) }) else { throw SQLiteError(code: 0, message: "no group id") }
        groupIDs[group.key] = (id, group.name, group.bundlePath)
        return id
    }

    private func bucketID(for path: String) throws -> Int64 {
        if let id = bucketIDs[path] { return id }
        try database.run("INSERT OR IGNORE INTO buckets (path) VALUES (?)", [.text(path)])
        let lookup = try database.prepare("SELECT id FROM buckets WHERE path = ?")
        try lookup.bind([.text(path)])
        guard let id = try lookup.first({ $0.int64(0) }) else { throw SQLiteError(code: 0, message: "no bucket id") }
        bucketIDs[path] = id
        return id
    }

    // MARK: Reading

    public func memorySamples(since: TimeInterval, until: TimeInterval = .infinity) throws -> [MemorySample] {
        let statement = try database.prepare(
            "SELECT * FROM memory_samples WHERE time >= ? AND time <= ? ORDER BY time")
        try statement.bind([.double(since), .double(until)])
        return try statement.rows(Self.memorySample)
    }

    public func latestMemorySample() throws -> MemorySample? {
        try database.prepare("SELECT * FROM memory_samples ORDER BY time DESC LIMIT 1").first(Self.memorySample)
    }

    private static func memorySample(_ row: Statement) -> MemorySample {
        MemorySample(
            time: row.double(0), pressure: PressureLevel(rawLevel: row.int(1)), swapInRate: row.double(2),
            swapOutRate: row.double(3), compressionRate: row.double(4), decompressionRate: row.double(5),
            pageInRate: row.double(6), compressorBytes: row.uint64(7), swapUsedBytes: row.uint64(8),
            physicalBytes: row.uint64(9))
    }

    public func appSamples(since: TimeInterval, until: TimeInterval = .infinity) throws -> [AppSample] {
        let times = try database.prepare(
            "SELECT time, skipped_processes FROM app_sample_times WHERE time >= ? AND time <= ? ORDER BY time")
        try times.bind([.double(since), .double(until)])
        var samples = try times.rows { AppSample(time: $0.double(0), groups: [], skippedProcesses: $0.int(1)) }
        guard !samples.isEmpty else { return [] }
        let rows = try database.prepare(
            """
            SELECT s.time, g.key, g.name, g.bundle_path, s.footprint_bytes, s.process_count, s.largest_pid
            FROM app_memory_samples s JOIN app_groups g ON g.id = s.group_id
            WHERE s.time >= ? AND s.time <= ? ORDER BY s.time, s.footprint_bytes DESC
            """)
        try rows.bind([.double(since), .double(until)])
        var index: [TimeInterval: Int] = [:]
        for (i, sample) in samples.enumerated() { index[sample.time] = i }
        _ = try rows.rows { row in
            guard let i = index[row.double(0)] else { return }
            samples[i].groups.append(
                AppGroup(
                    key: row.text(1), name: row.text(2), bundlePath: row.optionalText(3),
                    footprintBytes: row.uint64(4), processCount: row.int(5), largestPID: Int32(row.int(6))))
        }
        return samples
    }

    public func latestAppSample() throws -> AppSample? {
        guard
            let time = try database.prepare("SELECT time FROM app_sample_times ORDER BY time DESC LIMIT 1")
                .first({ $0.double(0) })
        else { return nil }
        return try appSamples(since: time, until: time).first
    }

    public func diskSamples(since: TimeInterval, until: TimeInterval = .infinity) throws -> [DiskSample] {
        let statement = try database.prepare(
            "SELECT * FROM disk_samples WHERE time >= ? AND time <= ? ORDER BY time")
        try statement.bind([.double(since), .double(until)])
        return try statement.rows {
            DiskSample(
                time: $0.double(0), availableBytes: $0.uint64(1), importantAvailableBytes: $0.uint64(2),
                totalBytes: $0.uint64(3))
        }
    }

    public func latestDiskSample() throws -> DiskSample? {
        try database.prepare("SELECT * FROM disk_samples ORDER BY time DESC LIMIT 1").first {
            DiskSample(
                time: $0.double(0), availableBytes: $0.uint64(1), importantAvailableBytes: $0.uint64(2),
                totalBytes: $0.uint64(3))
        }
    }

    public func bucketSizes(since: TimeInterval, until: TimeInterval = .infinity) throws -> [BucketSize] {
        let statement = try database.prepare(
            """
            SELECT s.time, b.path, s.bytes, s.status, \(sizeColumns) FROM bucket_sizes s JOIN buckets b ON b.id = s.bucket_id
            WHERE s.time >= ? AND s.time <= ? ORDER BY s.time
            """)
        try statement.bind([.double(since), .double(until)])
        return try statement.rows {
            BucketSize(
                time: $0.double(0), path: $0.text(1), bytes: $0.uint64(2),
                status: BucketStatus(rawValue: $0.int(3)) ?? .ok, elapsed: $0.isNull(4) ? nil : $0.double(4),
                created: $0.isNull(5) ? nil : $0.double(5))
        }
    }

    /// The most recent size of every bucket before `before`: all of them for deciding what to size next, and older
    /// ones as the starting point for folders deleted since.
    public func latestBucketSizes(before: TimeInterval = .infinity) throws -> [BucketSize] {
        let statement = try database.prepare(
            """
            SELECT s.time, b.path, s.bytes, s.status, \(sizeColumns) FROM bucket_sizes s JOIN buckets b ON b.id = s.bucket_id
            WHERE s.time = (SELECT MAX(time) FROM bucket_sizes WHERE bucket_id = s.bucket_id AND time < ?)
            """)
        try statement.bind([.double(before)])
        return try statement.rows {
            BucketSize(
                time: $0.double(0), path: $0.text(1), bytes: $0.uint64(2),
                status: BucketStatus(rawValue: $0.int(3)) ?? .ok, elapsed: $0.isNull(4) ? nil : $0.double(4),
                created: $0.isNull(5) ? nil : $0.double(5))
        }
    }

    public func bucketEvents(since: TimeInterval) throws -> [BucketEventCount] {
        let statement = try database.prepare(
            """
            SELECT e.hour, b.path, e.events FROM fsevent_buckets e JOIN buckets b ON b.id = e.bucket_id
            WHERE e.hour >= ? ORDER BY e.hour
            """)
        try statement.bind([.double(since)])
        return try statement.rows { BucketEventCount(hour: $0.double(0), path: $0.text(1), events: $0.int(2)) }
    }

    public func latestSnapshotCount() throws -> SnapshotCount? {
        try database.prepare("SELECT time, count FROM snapshot_counts ORDER BY time DESC LIMIT 1")
            .first { SnapshotCount(time: $0.double(0), count: $0.int(1)) }
    }

    public func alerts(since: TimeInterval, limit: Int = 1000) throws -> [StoredAlert] {
        let statement = try database.prepare(
            "SELECT id, time, kind, title, body, payload FROM alerts WHERE time >= ? ORDER BY time DESC LIMIT ?")
        try statement.bind([.double(since), .int(limit)])
        return try statement.rows {
            StoredAlert(
                id: $0.int64(0), time: $0.double(1), kind: $0.text(2), title: $0.text(3), body: $0.text(4),
                payload: $0.text(5))
        }
    }

    public func rollups(metric: String, since: TimeInterval) throws -> [HourlyRollup] {
        let statement = try database.prepare(
            "SELECT hour, metric, min, max, mean, samples FROM hourly_rollups WHERE metric = ? AND hour >= ? ORDER BY hour"
        )
        try statement.bind([.text(metric), .double(since)])
        return try statement.rows {
            HourlyRollup(
                hour: $0.double(0), metric: $0.text(1), min: $0.double(2), max: $0.double(3), mean: $0.double(4),
                samples: $0.int(5))
        }
    }

    /// Row counts per table, for `rochectl status`.
    public func tableCounts() throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for table in [
            "memory_samples", "app_memory_samples", "disk_samples", "bucket_sizes", "fsevent_buckets",
            "snapshot_counts", "hourly_rollups", "alerts",
        ] {
            counts[table] = try database.prepare("SELECT COUNT(*) FROM \(table)").first { $0.int(0) } ?? 0
        }
        return counts
    }

    /// The database file size plus its WAL, in bytes.
    public nonisolated func fileSize() -> UInt64 {
        [url.path, url.path + "-wal"].reduce(0) { total, path in
            total + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0)
        }
    }

    // MARK: Retention

    static let rollupMetrics: [(metric: String, table: String, expression: String)] = [
        ("swap_rate", "memory_samples", "swap_in + swap_out"),
        ("pressure", "memory_samples", "pressure"),
        ("compressor_bytes", "memory_samples", "compressor_bytes"),
        ("swap_used_bytes", "memory_samples", "swap_used_bytes"),
        ("disk_available_bytes", "disk_samples", "available_bytes"),
    ]

    /// Rolls complete hours up into `hourly_rollups`, then deletes data past retention.
    @discardableResult
    public func prune(now: TimeInterval, retention: Retention = Retention()) throws -> PruneReport {
        let currentHour = (now / 3600).rounded(.down) * 3600
        return try database.transaction {
            let through = Double(try state("rollup.through") ?? "") ?? 0
            // Raw samples older than retention are gone anyway, so don't scan from the epoch.
            let from = max(through, currentHour - retention.memorySamples - 3600)
            var hours = Set<Double>()
            for item in Self.rollupMetrics {
                let statement = try database.prepare(
                    """
                    INSERT OR REPLACE INTO hourly_rollups
                    SELECT CAST(time / 3600 AS INTEGER) * 3600.0 AS hour, ?, MIN(v), MAX(v), AVG(v), COUNT(*)
                    FROM (SELECT time, \(item.expression) AS v FROM \(item.table) WHERE time >= ? AND time < ?)
                    GROUP BY hour
                    RETURNING hour
                    """)
                try statement.bind([.text(item.metric), .double(from), .double(currentHour)])
                hours.formUnion(try statement.rows { $0.double(0) })
            }
            try setState("rollup.through", String(currentHour))

            var deleted = 0
            func delete(_ sql: String, olderThan age: TimeInterval) throws {
                try database.run(sql, [.double(now - age)])
                deleted += database.changes
            }
            try delete("DELETE FROM memory_samples WHERE time < ?", olderThan: retention.memorySamples)
            try delete("DELETE FROM app_memory_samples WHERE time < ?", olderThan: retention.appSamples)
            try delete("DELETE FROM app_sample_times WHERE time < ?", olderThan: retention.appSamples)
            try delete("DELETE FROM disk_samples WHERE time < ?", olderThan: retention.diskSamples)
            try delete("DELETE FROM bucket_sizes WHERE time < ?", olderThan: retention.bucketSizes)
            try delete("DELETE FROM fsevent_buckets WHERE hour < ?", olderThan: retention.bucketSizes)
            try delete("DELETE FROM snapshot_counts WHERE time < ?", olderThan: retention.bucketSizes)
            try delete("DELETE FROM hourly_rollups WHERE hour < ?", olderThan: retention.rollups)
            try delete("DELETE FROM alerts WHERE time < ?", olderThan: retention.alerts)
            try database.execute(
                "DELETE FROM app_groups WHERE id NOT IN (SELECT DISTINCT group_id FROM app_memory_samples)")
            deleted += database.changes
            groupIDs.removeAll()
            return PruneReport(rowsDeleted: deleted, hoursRolledUp: hours.count)
        }
    }

    /// Lets SQLite refresh its query planner statistics; cheap, run after pruning.
    public func optimize() throws {
        try database.execute("PRAGMA optimize")
    }
}
