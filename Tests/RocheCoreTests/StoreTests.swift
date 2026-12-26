import Foundation
import Testing

@testable import RocheCore

@Suite struct MigrationTests {
    @Test func freshDatabaseIsAtTheLatestVersion() async throws {
        let directory = try TemporaryDirectory()
        let store = try Store(url: directory.file("roche.sqlite"))
        #expect(await store.schemaVersion == Migrations.all.count)
        #expect(try await store.tableCounts()["memory_samples"] == 0)
    }

    @Test func reopeningRunsNothingAndKeepsData() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try await Store(url: url).write(
            SampleBatch(memory: [MemorySample(time: 1, pressure: .normal, swapInRate: 0, swapOutRate: 0)]))
        let reopened = try Store(url: url)
        #expect(try await reopened.memorySamples(since: 0).count == 1)
    }

    @Test func sizesWrittenBeforeElapsedWasStoredReadBackWithoutIt() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        do {
            let database = try SQLiteDatabase(path: url.path)
            try Migrations.migrate(database, migrations: Array(Migrations.all.prefix(1)))
            try database.execute(
                "INSERT INTO buckets (id, path) VALUES (1, '/a'); INSERT INTO bucket_sizes VALUES (5, 1, 100, 0);")
        }
        let store = try Store(url: url)
        #expect(await store.schemaVersion == Migrations.all.count)
        #expect(try await store.latestBucketSizes() == [BucketSize(time: 5, path: "/a", bytes: 100, status: .ok)])
    }

    @Test func sizesWrittenBeforeCreationTimesKeepTheirValuesAndNewOnesStoreThem() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        do {
            let database = try SQLiteDatabase(path: url.path)
            try Migrations.migrate(database, migrations: Array(Migrations.all.prefix(2)))
            try database.execute(
                "INSERT INTO buckets (id, path) VALUES (1, '/a'); INSERT INTO bucket_sizes VALUES (5, 1, 100, 0, 0.5);")
        }
        let store = try Store(url: url)
        let old = BucketSize(time: 5, path: "/a", bytes: 100, status: .ok, elapsed: 0.5)
        #expect(try await store.latestBucketSizes() == [old])
        let new = BucketSize(time: 9, path: "/b", bytes: 7, status: .ok, elapsed: 0.1, created: 8)
        try await store.write(SampleBatch(bucketSizes: [new]))
        #expect(try await store.bucketSizes(since: 0) == [old, new])
        #expect(try await store.latestBucketSizes().first { $0.path == "/b" }?.created == 8)
    }

    @Test func migrationsApplyInOrderFromTheStoredVersion() throws {
        let directory = try TemporaryDirectory()
        let database = try SQLiteDatabase(path: directory.file("m.sqlite").path)
        let steps = [
            "CREATE TABLE t (a INTEGER); INSERT INTO t VALUES (1);",
            "ALTER TABLE t ADD COLUMN b INTEGER DEFAULT 2;",
            "INSERT INTO t (a) VALUES (3);",
        ]
        try Migrations.migrate(database, migrations: Array(steps.prefix(1)))
        #expect(database.userVersion == 1)
        try Migrations.migrate(database, migrations: steps)
        #expect(database.userVersion == 3)
        let rows = try database.prepare("SELECT a, b FROM t ORDER BY a").rows { [$0.int(0), $0.int(1)] }
        #expect(rows == [[1, 2], [3, 2]])
        try Migrations.migrate(database, migrations: steps)
        #expect(try database.prepare("SELECT COUNT(*) FROM t").first { $0.int(0) } == 2)
    }

    @Test func aFailingMigrationRollsBackAndKeepsTheVersion() throws {
        let directory = try TemporaryDirectory()
        let database = try SQLiteDatabase(path: directory.file("m.sqlite").path)
        let steps = ["CREATE TABLE t (a INTEGER);", "INSERT INTO t VALUES (1); THIS IS NOT SQL;"]
        #expect(throws: SQLiteError.self) { try Migrations.migrate(database, migrations: steps) }
        #expect(database.userVersion == 1)
        #expect(try database.prepare("SELECT COUNT(*) FROM t").first { $0.int(0) } == 0)
    }
}

@Suite struct StoreTests {
    let directory: TemporaryDirectory
    let store: Store

    init() throws {
        directory = try TemporaryDirectory()
        store = try Store(url: directory.file("roche.sqlite"))
    }

    func group(_ name: String, _ bytes: UInt64) -> AppGroup {
        AppGroup(
            key: "/Applications/\(name).app", name: name, bundlePath: "/Applications/\(name).app",
            footprintBytes: bytes, processCount: 2, largestPID: 42)
    }

    @Test func samplesRoundTrip() async throws {
        let memory = MemorySample(
            time: 10, pressure: .critical, swapInRate: 1, swapOutRate: 2, compressionRate: 3, decompressionRate: 4,
            pageInRate: 5, compressorBytes: 6, swapUsedBytes: 7, physicalBytes: 8)
        let apps = AppSample(time: 10, groups: [group("Xcode", 500), group("Slack", 100)], skippedProcesses: 3)
        let disk = DiskSample(time: 10, availableBytes: 1, importantAvailableBytes: 2, totalBytes: 3)
        try await store.write(SampleBatch(memory: [memory], apps: [apps], disk: [disk]))

        #expect(try await store.memorySamples(since: 0) == [memory])
        #expect(try await store.latestMemorySample() == memory)
        #expect(try await store.appSamples(since: 0) == [apps])
        #expect(try await store.latestAppSample() == apps)
        #expect(try await store.diskSamples(since: 0) == [disk])
        #expect(try await store.latestDiskSample() == disk)
    }

    @Test func appGroupsAreStoredOnceAndRenamesStick() async throws {
        try await store.write(SampleBatch(apps: [AppSample(time: 1, groups: [group("Xcode", 1)])]))
        var renamed = group("Xcode", 2)
        renamed.name = "Xcode Beta"
        try await store.write(SampleBatch(apps: [AppSample(time: 2, groups: [renamed])]))
        let samples = try await store.appSamples(since: 0)
        #expect(samples.count == 2)
        #expect(samples[1].groups[0].name == "Xcode Beta")
    }

    @Test func bucketDataRoundTripsAndEventCountsAccumulate() async throws {
        try await store.write(
            SampleBatch(
                bucketSizes: [BucketSize(time: 5, path: "~/Downloads", bytes: 100, status: .unreadable)],
                bucketEvents: [BucketEventCount(hour: 0, path: "~/Downloads", events: 3)],
                snapshots: [SnapshotCount(time: 5, count: 2)]))
        try await store.write(SampleBatch(bucketEvents: [BucketEventCount(hour: 0, path: "~/Downloads", events: 4)]))
        #expect(
            try await store.bucketSizes(since: 0) == [
                BucketSize(time: 5, path: "~/Downloads", bytes: 100, status: .unreadable)
            ])
        #expect(try await store.bucketEvents(since: 0) == [BucketEventCount(hour: 0, path: "~/Downloads", events: 7)])
        #expect(try await store.latestSnapshotCount() == SnapshotCount(time: 5, count: 2))
        try await store.write(
            SampleBatch(bucketSizes: [BucketSize(time: 9, path: "~/Downloads", bytes: 300, status: .ok, elapsed: 0.25)])
        )
        #expect(try await store.latestBucketSizes().map(\.bytes) == [300])
        #expect(try await store.latestBucketSizes().map(\.elapsed) == [0.25])
        #expect(try await store.latestBucketSizes(before: 9).map(\.bytes) == [100])
    }

    @Test func alertsAndStateRoundTrip() async throws {
        let id = try await store.recordAlert(time: 3, kind: "disk", title: "T", body: "B", payload: "{}")
        #expect(
            try await store.alerts(since: 0) == [
                StoredAlert(id: id, time: 3, kind: "disk", title: "T", body: "B", payload: "{}")
            ])
        #expect(try await store.alerts(since: 4).isEmpty)
        try await store.setState("fsevents.lastEventID", "12345")
        #expect(try await store.state("fsevents.lastEventID") == "12345")
        #expect(try await store.state("missing") == nil)
    }

    @Test func pruneRollsUpHoursThenDeletesExpiredRows() async throws {
        let now: TimeInterval = 100 * 86_400
        var retention = Retention()
        retention.memorySamples = 3 * 3600
        let old = now - 4 * 3600
        let memory = (0..<720).map { i in
            MemorySample(
                time: old + Double(i) * 5, pressure: i < 360 ? .normal : .warning, swapInRate: Double(i), swapOutRate: 0
            )
        }
        let disk = [
            DiskSample(time: now - 15 * 86_400, availableBytes: 1, importantAvailableBytes: 1, totalBytes: 2),
            DiskSample(time: now - 60, availableBytes: 1, importantAvailableBytes: 1, totalBytes: 2),
        ]
        try await store.write(
            SampleBatch(
                memory: memory, apps: [AppSample(time: now - 15 * 86_400, groups: [group("Old", 1)])], disk: disk))
        let report = try await store.prune(now: now, retention: retention)

        #expect(try await store.memorySamples(since: 0).isEmpty)
        #expect(try await store.diskSamples(since: 0).count == 1)
        #expect(try await store.appSamples(since: 0).isEmpty)
        #expect(report.rowsDeleted >= 720 + 1 + 1 + 1)
        let swap = try await store.rollups(metric: "swap_rate", since: 0)
        #expect(swap.count == 1)
        #expect(swap.first?.samples == 720)
        #expect(swap.first?.min == 0)
        #expect(swap.first?.max == 719)
        #expect(try await store.rollups(metric: "pressure", since: 0).first?.max == 2)

        // A second prune doesn't roll the same hours up again or fail.
        let again = try await store.prune(now: now, retention: retention)
        #expect(again.hoursRolledUp == 0)
    }

    @Test func fileSizeIncludesTheWAL() async throws {
        try await store.write(
            SampleBatch(memory: [MemorySample(time: 1, pressure: .normal, swapInRate: 0, swapOutRate: 0)]))
        #expect(store.fileSize() > 0)
    }
}

@Suite struct ReadingStoreTests {
    /// A database as an older Roche left it, with a row of each thing whose columns have changed since.
    func database(version: Int, at url: URL) throws {
        let database = try SQLiteDatabase(path: url.path)
        try database.execute("PRAGMA journal_mode = WAL")
        try Migrations.migrate(database, migrations: Array(Migrations.all.prefix(version)))
        try database.execute("INSERT INTO buckets VALUES (1, '/a')")
        try database.execute(
            "INSERT INTO bucket_sizes (time, bucket_id, bytes, status) VALUES (100, 1, 5, 0)")
    }

    func version(of url: URL) throws -> Int {
        try SQLiteDatabase(path: url.path, access: .readWrite).userVersion
    }

    @Test(arguments: [1, 2])
    func readCommandsReadAnOlderDatabaseWithoutMigratingIt(schema: Int) async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try database(version: schema, at: url)
        let store = try #require(try await Store.forReading(url))
        // What status, disk, alerts and memory ask for.
        #expect(try await store.tableCounts()["bucket_sizes"] == 1)
        _ = try await store.allState()
        _ = try await store.latestMemorySample()
        _ = try await store.latestAppSample()
        _ = try await store.latestDiskSample()
        _ = try await store.diskSamples(since: 0)
        _ = try await store.appSamples(since: 0)
        _ = try await store.latestSnapshotCount()
        _ = try await store.alerts(since: 0)
        let expected = [BucketSize(time: 100, path: "/a", bytes: 5, status: .ok)]
        #expect(try await store.bucketSizes(since: 0) == expected)
        #expect(try await store.latestBucketSizes() == expected)
        #expect(try version(of: url) == schema)
        #expect(throws: StoreError.self) { try Store(maintaining: url) }
        #expect(try version(of: url) == schema)
    }

    @Test func aNewerDatabaseIsRefused() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try database(version: Migrations.all.count, at: url)
        try SQLiteDatabase(path: url.path).setUserVersion(Migrations.all.count + 1)
        await #expect(throws: StoreError.self) { try await Store.forReading(url) }
        #expect(throws: StoreError.self) { try Store(maintaining: url) }
        #expect(try version(of: url) == Migrations.all.count + 1)
    }

    @Test func aCopyWithoutItsSidecarFilesCanBeRead() async throws {
        let directory = try TemporaryDirectory()
        // A name that needs escaping in a file: URI.
        let url = directory.file("copy #1 100%?.sqlite")
        try database(version: Migrations.all.count, at: url)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        let store = try #require(try await Store.forReading(url))
        #expect(try await store.latestBucketSizes().count == 1)
    }

    @Test func aFileWithNothingInItHasNoHistory() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("empty.sqlite")
        try Data().write(to: url)
        #expect(try await Store.forReading(url) == nil)
        #expect(try Data(contentsOf: url).isEmpty)
    }
}
