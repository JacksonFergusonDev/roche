import Foundation
import Testing

@testable import RocheCore

@Suite struct BucketingTests {
    let bucketing = Bucketing(home: "/Users/x")

    @Test(arguments: [
        (
            "/System/Volumes/Data/Users/x/Library/Caches/com.apple.Safari/WebKit/x",
            "/Users/x/Library/Caches/com.apple.Safari"
        ),
        (
            "/Users/x/Library/Developer/Xcode/DerivedData/App-abc/Build/Intermediates",
            "/Users/x/Library/Developer/Xcode/DerivedData"
        ),
        ("/Users/x/Library/Developer/CoreSimulator/Devices/ABC/data", "/Users/x/Library/Developer/CoreSimulator"),
        ("/Users/x/Library/Containers/com.docker.docker/Data/vms/0", "/Users/x/Library/Containers/com.docker.docker"),
        (
            "/Users/x/Library/Application Support/MobileSync/Backup/123",
            "/Users/x/Library/Application Support/MobileSync/Backup"
        ),
        ("/Users/x/Library/Application Support/Slack/Cache", "/Users/x/Library/Application Support/Slack"),
        ("/Users/x/Downloads/big.iso.download", "/Users/x/Downloads"),
        ("/Users/x/.Trash", "/Users/x/.Trash"),
        ("/Users/x/Developer/app/node_modules/react/dist", "/Users/x/Developer/app/node_modules"),
        ("/Users/x/Developer/roche/.build/debug", "/Users/x/Developer/roche/.build"),
        ("/Users/x/Developer/roche/Sources", "/Users/x/Developer/roche"),
        ("/Users/x/.cargo/registry/cache/x", "/Users/x/.cargo/registry"),
        ("/Users/x/.npm/_cacache", "/Users/x/.npm"),
        ("/Library/Caches/com.apple.x/y", "/Library/Caches/com.apple.x"),
        ("/private/var/vm", "/private/var/vm"),
        ("/private/var/folders/ab/cdef/T", "/private/var/folders"),
        ("/Applications/Xcode.app/Contents/Developer", "/Applications/Xcode.app"),
        ("/opt/homebrew/Cellar/python/3.13", "/opt/homebrew/Cellar"),
    ])
    func buckets(path: String, bucket: String) {
        #expect(bucketing.bucket(for: path) == bucket)
    }

    @Test(arguments: [
        ("/Users/x", nil),
        ("/", nil),
        ("", nil),
        ("/Users/xavier/Developer/a/b", "/Users/xavier/Developer"),
        ("/Users/x//Downloads///f/", "/Users/x/Downloads"),
        ("/Users/x/Developer/app/node_modules/dep", "/Users/x/Developer/app/node_modules"),
        ("/Users/x/Developer/caf\u{e9}/src", "/Users/x/Developer/caf\u{e9}"),
        ("/private/tmp/a/b", "/private/tmp"),
        ("/System/Volumes/Data/Applications/Tool.app/Contents/x", "/Applications/Tool.app"),
    ])
    func unusualPaths(path: String, bucket: String?) {
        #expect(bucketing.bucket(for: path) == bucket)
    }

    @Test func aBatchCountsRepeatsAndChecksEachCargoTargetOnce() {
        var checked: [String] = []
        let target = "/Users/x/Developer/app/target"
        let counts = bucketing.counts(of: [
            target + "/debug/a/", target + "/debug/a/", target + "/debug/b/", "/Users/x/Downloads/f", "/Volumes/y",
        ]) {
            checked.append($0)
            return true
        }
        #expect(counts == [target: 3, "/Users/x/Downloads": 1])
        #expect(checked == [target])
    }

    @Test func realFileEventsArriveAsPaths() async throws {
        let directory = try TemporaryDirectory()
        let source = FSEventStreamSource(root: directory.url.path, latency: 0.05)
        let (stream, continuation) = AsyncStream.makeStream(of: FileEventBatch.self)
        #expect(source.start(since: nil) { continuation.yield($0) })
        defer { source.stop() }
        let folder = directory.url.appendingPathComponent("caf\u{e9} folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([1]).write(to: folder.appendingPathComponent("file"))
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            continuation.finish()
        }
        defer { timeout.cancel() }
        var seen = false
        for await batch in stream where batch.paths.contains(where: { $0.contains(" folder") }) {
            seen = true
            break
        }
        #expect(seen)
    }

    @Test func ignoresRochesOwnFilesAndSystemIndexes() {
        #expect(bucketing.bucket(for: "/Users/x/Library/Application Support/Roche") == nil)
        #expect(bucketing.bucket(for: "/System/Volumes/Data/.fseventsd") == nil)
        #expect(bucketing.bucket(for: "/") == nil)
        #expect(bucketing.bucket(for: "/Users/x/Library/CloudStorage/GoogleDrive-a/My Drive/f.txt") == nil)
        #expect(bucketing.bucket(for: "/Users/x/Library/Mobile Documents/com~apple~CloudDocs/f") == nil)
        #expect(bucketing.bucket(for: "/Volumes/External/f") == nil)
        #expect(bucketing.bucket(for: "/Users/x/Library/Photos/Libraries/Syndication.photoslibrary/x") == nil)
        #expect(bucketing.bucket(for: "/System/Volumes/Preboot/x") == nil)
        #expect(bucketing.bucket(for: "/System/Volumes/Data/Users/x/Downloads/f") == "/Users/x/Downloads")
    }
}

@Suite struct BucketTrackerTests {
    @Test func eventDrivenBucketsWaitTheMinimumIntervalAndStretchWhenSlow() {
        var tracker = BucketTracker()
        tracker.record(events: ["/a": 3, "/b": 9])
        #expect(tracker.due(now: 0) == ["/b", "/a"])
        tracker.sized("/a", at: 0, elapsed: 0.01)
        tracker.sized("/b", at: 0, elapsed: 2)  // 2 s to size: 3000 s minimum
        tracker.record(events: ["/a": 1, "/b": 1])
        #expect(tracker.due(now: 200).isEmpty)
        #expect(tracker.due(now: 300) == ["/a"])
        #expect(tracker.due(now: 600) == ["/a"])
        #expect(tracker.due(now: 3000) == ["/a", "/b"])
    }

    @Test func quietBucketsAreNotSized() {
        var tracker = BucketTracker()
        tracker.record(events: ["/a": 1])
        tracker.sized("/a", at: 0, elapsed: 0)
        #expect(tracker.due(now: 10_000).isEmpty)
    }

    @Test func watchlistIsHourlyWhenActiveAndDailyWhenQuiet() {
        var tracker = BucketTracker()
        tracker.setWatchlist(["/w", "/docker"])
        tracker.alwaysHourly = ["/docker"]
        #expect(Set(tracker.due(now: 0)) == ["/w", "/docker"])
        tracker.sized("/w", at: 0, elapsed: 1)
        tracker.sized("/docker", at: 0, elapsed: 1)
        #expect(tracker.due(now: 3600) == ["/docker"])
        // Events in a child bucket don't make the watchlist parent due.
        tracker.record(events: ["/w/sub": 2])
        #expect(!tracker.due(now: 3600).contains("/w"))
        // Its own events make it due after the event interval (1 s to size: 25 minutes).
        tracker.record(events: ["/w": 2])
        #expect(!tracker.due(now: 1200).contains("/w"))
        #expect(tracker.due(now: 1500).contains("/w"))
        tracker.sized("/w", at: 3600, elapsed: 30)  // slow: 45000 s stretch, capped at an hour
        tracker.record(events: ["/w": 1])
        #expect(!tracker.due(now: 3600 + 1800).contains("/w"))
        #expect(tracker.due(now: 7200).contains("/w"))
        tracker.sized("/w", at: 7200, elapsed: 30)
        #expect(!tracker.due(now: 7200 + 3600).contains("/w"))
        #expect(tracker.due(now: 7200 + 86_400).contains("/w"))
    }

    @Test func priorityWatchlistRefreshesOldBaselinesBeforeAnEventBacklog() {
        var tracker = BucketTracker()
        tracker.setWatchlist(["/cache", "/other"])
        tracker.priorityWatchlist = ["/cache"]
        tracker.sized("/cache", at: 0, elapsed: 0)
        tracker.sized("/busy", at: 0, elapsed: 0)
        tracker.record(events: ["/busy": 50, "/new": 100])
        #expect(!tracker.due(now: tracker.quietWatchlistInterval - 1).contains("/cache"))
        #expect(tracker.due(now: tracker.quietWatchlistInterval) == ["/cache", "/new", "/busy", "/other"])
        tracker.sized("/cache", at: tracker.quietWatchlistInterval, elapsed: 0)
        #expect(!tracker.due(now: tracker.quietWatchlistInterval + 3600).contains("/cache"))
    }

    @Test func pendingEventsAreHandedOutOnce() {
        var tracker = BucketTracker()
        tracker.record(events: ["/a": 2])
        tracker.record(events: ["/a": 3])
        #expect(tracker.takePendingEvents() == ["/a": 5])
        #expect(tracker.takePendingEvents().isEmpty)
    }

    @Test func restoreUsesSavedSizeTimes() {
        var tracker = BucketTracker()
        tracker.setWatchlist(["/w"])
        tracker.restore([BucketSize(time: 100, path: "/w", bytes: 1, status: .ok)])
        #expect(tracker.due(now: 200).isEmpty)
    }
}

@Suite struct WatchlistTests {
    @Test func expandsHomeGlobAndBrewCache() {
        let listing = ["/Users/x/Library/Containers": ["a", "b"]]
        let paths = Watchlist.expand(
            ["~/Downloads", "~/Library/Containers/*/Data/Library/Caches", "brew:cache", "~/Downloads"],
            home: "/Users/x", brewCache: "/Users/x/Library/Caches/Homebrew", list: { listing[$0] ?? [] })
        #expect(
            paths == [
                "/Users/x/Downloads", "/Users/x/Library/Containers/a/Data/Library/Caches",
                "/Users/x/Library/Containers/b/Data/Library/Caches", "/Users/x/Library/Caches/Homebrew",
            ])
    }

    @Test func brewCacheIsSkippedWithoutHomebrew() {
        #expect(Watchlist.expand(["brew:cache"], home: "/Users/x", brewCache: nil).isEmpty)
    }

    @Test func snapshotParsing() {
        let output = """
            Snapshots for disk /:
            com.apple.TimeMachine.2026-11-21-101010.local
            com.apple.os.update-ABC
            """
        #expect(LocalSnapshots.parse(output) == 2)
        #expect(LocalSnapshots.parse("Snapshots for disk /:\n") == 0)
    }
}

@Suite struct SizerTests {
    /// Builds: root/a (10 000 bytes), root/sub/b (50 000), root/sub/deep/c (1 byte), root/link -> sub (symlink),
    /// root/hard (hard link to a), root/locked/secret (unreadable directory).
    func makeTree() throws -> (TemporaryDirectory, String) {
        let directory = try TemporaryDirectory()
        let root = directory.url.appendingPathComponent("root").path
        let manager = FileManager.default
        try manager.createDirectory(atPath: root + "/sub/deep", withIntermediateDirectories: true)
        try manager.createDirectory(atPath: root + "/locked", withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10_000).write(to: URL(fileURLWithPath: root + "/a"))
        try Data(repeating: 2, count: 50_000).write(to: URL(fileURLWithPath: root + "/sub/b"))
        try Data([3]).write(to: URL(fileURLWithPath: root + "/sub/deep/c"))
        try Data(repeating: 4, count: 70_000).write(to: URL(fileURLWithPath: root + "/locked/secret"))
        try manager.createSymbolicLink(atPath: root + "/link", withDestinationPath: root + "/sub")
        try manager.linkItem(atPath: root + "/a", toPath: root + "/hard")
        chmod(root + "/locked", 0)
        return (directory, root)
    }

    func allocated(_ path: String) -> UInt64 {
        var info = stat()
        lstat(path, &info)
        return UInt64(info.st_blocks) * 512
    }

    @Test func sizesMatchAllocatedBlocksAndSkipLinksAndLockedFolders() throws {
        let (directory, root) = try makeTree()
        defer { chmod(root + "/locked", 0o755) }
        _ = directory
        let result = BulkDirectorySizer().size(root, deadline: nil)
        let expected =
            allocated(root + "/a") + allocated(root + "/sub/b") + allocated(root + "/sub/deep/c")
            + allocated(root + "/link")
        #expect(result.bytes == expected)
        #expect(result.files == 4)  // a (hard link counted once), b, c, the symlink itself
        #expect(result.directories == 3)  // root, sub, deep
        #expect(result.unreadableDirectories == 1)
        #expect(result.status == .unreadable)
    }

    @Test func missingFolder() {
        let result = BulkDirectorySizer().size("/nonexistent-roche-test", deadline: nil)
        #expect(result.status == .missing)
        #expect(result.bytes == 0)
    }

    @Test func aWalkResumesAfterItsDeadline() throws {
        let (directory, root) = try makeTree()
        defer { chmod(root + "/locked", 0o755) }
        _ = directory
        var walk = SizingWalk(path: root)
        // An already-passed deadline still visits one directory per call.
        var calls = 0
        while !walk.run(until: .now - .seconds(1)) { calls += 1 }
        #expect(calls >= 2)
        #expect(walk.result.bytes == BulkDirectorySizer().size(root, deadline: nil).bytes)
        #expect(walk.result.status == .unreadable)
    }

    @Test func photosLibrariesAreSkipped() throws {
        let directory = try TemporaryDirectory()
        let root = directory.url.appendingPathComponent("Pictures").path
        try FileManager.default.createDirectory(
            atPath: root + "/Photos Library.photoslibrary/originals", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            atPath: root + "/Photo Booth Library/Pictures", withIntermediateDirectories: true)
        try Data(repeating: 1, count: 50_000).write(
            to: URL(fileURLWithPath: root + "/Photo Booth Library/Pictures/p"))
        try Data(repeating: 1, count: 50_000).write(
            to: URL(fileURLWithPath: root + "/Photos Library.photoslibrary/originals/p"))
        var walk = SizingWalk(path: root)
        let finished = walk.run(until: nil)
        #expect(finished)
        #expect(walk.result.directories == 1)
        #expect(walk.result.status == .ok)
    }

    @Test func partialWalkReportsPartial() throws {
        let (directory, root) = try makeTree()
        defer { chmod(root + "/locked", 0o755) }
        _ = directory
        var walk = SizingWalk(path: root)
        walk.run(until: .now - .seconds(1))
        #expect(walk.result.status == .partial)
    }
}

@Test func restoredBucketsWithoutASizingTimeAreNotAssumedQuick() {
    var tracker = BucketTracker()
    tracker.restore([BucketSize(time: 10, path: "/a", bytes: 1, status: .ok)])
    #expect(tracker.entries["/a"]?.lastElapsed == 1)
}

@Test func restoredSizingTimesKeepQuickFoldersQuick() {
    var tracker = BucketTracker()
    tracker.restore([BucketSize(time: 10, path: "/a", bytes: 1, status: .ok, elapsed: 0.01)])
    tracker.record(events: ["/a": 1])
    #expect(tracker.entries["/a"]?.lastElapsed == 0.01)
    // A quick folder is due again after the minimum interval, not the 25 minutes a one-second folder waits.
    #expect(tracker.due(now: 10 + 5 * 60) == ["/a"])
}

@Test func changedFoldersGoAheadOfNeverSizedWatchlistFoldersBusiestFirst() {
    var tracker = BucketTracker()
    tracker.setWatchlist(["/w1", "/w2", "/downloads"])
    tracker.sized("/downloads", at: 0, elapsed: 0.3)
    tracker.record(events: ["/downloads": 1, "/busy": 5])
    #expect(tracker.due(now: 450) == ["/busy", "/downloads", "/w1", "/w2"])
}

@Test func restoreMarksBucketsWithLaterEventsAsChanged() {
    var tracker = BucketTracker()
    tracker.setWatchlist(["/d"])
    tracker.restore(
        [
            BucketSize(time: 4000, path: "/d", bytes: 1, status: .ok),
            BucketSize(time: 9000, path: "/q", bytes: 1, status: .ok),
        ],
        events: [
            BucketEventCount(hour: 3600, path: "/d", events: 4),
            BucketEventCount(hour: 3600, path: "/q", events: 2),
        ])
    #expect(tracker.entries["/d"]?.eventsSinceSized == 4)
    #expect(tracker.entries["/q"]?.eventsSinceSized == 0)
    #expect(tracker.due(now: 4000 + 1500).contains("/d"))
}

@Suite struct CreationEvidenceTests {
    func result(_ bytes: UInt64, _ status: BucketStatus = .ok, created: TimeInterval? = 500) -> SizeResult {
        SizeResult(
            path: "/a", bytes: bytes, files: 1, directories: 1, status: status, unreadableDirectories: 0,
            elapsed: 0.01, created: created)
    }

    @Test func creationTimeIsKeptOnlyWhenNothingWasThereBefore() {
        var tracker = BucketTracker()
        #expect(tracker.record(result(10), at: 600).created == 500)  // never measured
        #expect(tracker.record(result(20), at: 900).created == 500)  // the same folder
        #expect(tracker.record(result(30, created: 1000), at: 1200).created == nil)  // recreated over contents
        #expect(tracker.record(result(0, .missing, created: nil), at: 1500).created == nil)
        #expect(tracker.record(result(40, created: 1600), at: 1800).created == 1600)  // was missing
        _ = tracker.record(result(0), at: 2100)
        #expect(tracker.record(result(50, created: 2200), at: 2400).created == 2200)  // was empty
    }

    @Test func aRestoredFolderWithContentsGetsNoCreationTime() {
        var tracker = BucketTracker()
        tracker.restore([BucketSize(time: 10, path: "/a", bytes: 5, status: .ok)])
        #expect(tracker.record(result(10), at: 600).created == nil)
        var emptied = BucketTracker()
        emptied.restore([BucketSize(time: 10, path: "/a", bytes: 0, status: .missing)])
        #expect(emptied.record(result(10), at: 600).created == 500)
    }

    @Test func aFolderThatCouldNotBeReadWasNotSeenEmpty() {
        var tracker = BucketTracker()
        _ = tracker.record(result(0, .unreadable, created: nil), at: 600)
        #expect(tracker.record(result(5), at: 900).created == nil)
        var restored = BucketTracker()
        restored.restore([BucketSize(time: 10, path: "/a", bytes: 0, status: .unreadable)])
        #expect(restored.record(result(5), at: 900).created == nil)
    }

    @Test func aRestartRemembersAYoungFolder() {
        var tracker = BucketTracker()
        tracker.restore([BucketSize(time: 700, path: "/a", bytes: 5, status: .ok, created: 500)])
        #expect(tracker.entries["/a"]?.isNew(at: 800) == true)
        #expect(tracker.record(result(9), at: 900).created == 500)
    }

    @Test func aWalkReadsTheFoldersBirthTime() throws {
        let directory = try TemporaryDirectory()
        let before = Date().timeIntervalSince1970
        let root = directory.url.appendingPathComponent("new").path
        try FileManager.default.createDirectory(atPath: root + "/inner", withIntermediateDirectories: true)
        let created = try #require(BulkDirectorySizer().size(root, deadline: nil).created)
        #expect(created >= before.rounded(.down) && created <= Date().timeIntervalSince1970)
    }
}
