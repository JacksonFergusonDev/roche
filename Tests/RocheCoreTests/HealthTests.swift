import Foundation
import Testing

@testable import RocheCore

@Suite struct HealthTests {
    static let now: TimeInterval = 1_000_000
    let now = HealthTests.now

    /// A Roche that has run for a day with everything up to date.
    func healthy() -> HealthInput {
        HealthInput(
            now: now, app: .running(since: now - 86_400), lastMemorySample: now - 30, lastDiskSample: now - 30,
            diskAvailableBytes: 100_000_000_000, lastMeasurement: now - 60,
            state: AppHealthState(
                sizing: SizingState(backlog: Backlog()), fullDiskAccess: true, notificationsAllowed: true,
                historyPaused: false),
            database: DatabaseHealth(
                exists: true, bytes: 40_000_000, schemaVersion: Store.latestSchemaVersion, integrityProblems: []))
    }

    func check(_ input: HealthInput, _ id: HealthCheck.ID) -> HealthCheck? {
        Health.evaluate(input).checks.first { $0.id == id }
    }

    func severity(_ id: HealthCheck.ID, _ change: (inout HealthInput) -> Void) -> HealthSeverity? {
        var input = healthy()
        change(&input)
        return check(input, id)?.severity
    }

    @Test func aHealthyRocheHasNothingToReport() {
        let report = Health.evaluate(healthy())
        #expect(report.status == .ok)
        #expect(report.attention.isEmpty)
        #expect(report.menuAttention.isEmpty)
    }

    @Test(arguments: [HealthCheck.ID.memorySamples, .diskSamples])
    func samplesGoStaleAfterFiveMinutes(id: HealthCheck.ID) {
        func set(_ input: inout HealthInput, _ time: TimeInterval?) {
            if id == .memorySamples { input.lastMemorySample = time } else { input.lastDiskSample = time }
        }
        #expect(severity(id) { set(&$0, now - 300) } == .ok)
        #expect(severity(id) { set(&$0, now - 301) } == .problem)
        #expect(severity(id) { set(&$0, nil) } == .problem)
    }

    @Test func aMacThatJustWokeOrAnAppThatJustStartedIsNotBlamed() {
        func overdue(_ input: inout HealthInput) {
            input.lastMemorySample = now - 8 * 3600
            input.lastDiskSample = nil
            input.lastMeasurement = now - 8 * 3600
            input.state.sizing = SizingState(backlog: Backlog(since: now - 3600))
        }
        for woke in [true, false] {
            var input = healthy()
            overdue(&input)
            if woke { input.lastWake = now - 60 } else { input.app = .running(since: now - 60) }
            #expect(Health.evaluate(input).status == .ok)
        }
        // Samples are due five minutes after either, folder sizes half an hour after.
        #expect(
            severity(.memorySamples) {
                overdue(&$0); $0.lastWake = now - 300
            } == .ok)
        #expect(
            severity(.memorySamples) {
                overdue(&$0); $0.lastWake = now - 301
            } == .problem)
        #expect(
            severity(.folderMeasurements) {
                overdue(&$0); $0.lastWake = now - 1800
            } == .ok)
        #expect(
            severity(.folderMeasurements) {
                overdue(&$0); $0.lastWake = now - 1801
            } == .problem)
    }

    func behind(pause: SizingPause? = nil, progressing: Bool = false) -> HealthInput {
        var input = healthy()
        input.state.sizing = SizingState(
            pause: pause, backlog: Backlog(since: now - 600, progressing: progressing))
        return input
    }

    @Test func behindWithNothingToExplainItIsAProblemWithARestart() {
        let input = behind()
        #expect(check(input, .folderMeasurements)?.severity == .problem)
        #expect(check(input, .folderMeasurements)?.action == "Quit Roche and open it again.")
        // A walk in progress will get there, so there's nothing to do.
        let walking = behind(progressing: true)
        #expect(check(walking, .folderMeasurements)?.severity == .notice)
        #expect(check(walking, .folderMeasurements)?.action == nil)
    }

    @Test func keepingUpIsFineHoweverOldTheNewestMeasurement() {
        var input = healthy()
        input.lastMeasurement = now - 8 * 3600
        input.recentEvents = 1_000_000
        #expect(Health.evaluate(input).status == .ok)
    }

    @Test func timesAheadOfTheClockAreUnknownNotFresh() {
        #expect(severity(.memorySamples) { $0.lastMemorySample = now + 60 } == .ok)
        #expect(severity(.memorySamples) { $0.lastMemorySample = now + 61 } == .problem)
        #expect(severity(.diskSamples) { $0.lastDiskSample = now + 86_400 } == .problem)
        #expect(
            severity(.memorySamples) {
                $0.lastMemorySample = nil; $0.lastWake = now + 86_400
            } == .problem)
    }

    @Test func morethanOneRunningCopyIsANotice() {
        #expect(severity(.appCopies) { $0.runningCopies = 1 } == nil)
        #expect(severity(.appCopies) { $0.runningCopies = 2 } == .notice)
    }

    @Test func stateFromAnOlderOrNewerRocheKeepsWhatItCan() throws {
        let older = try #require(AppHealthState.decode(#"{"fullDiskAccess":false,"sizing":{}}"#))
        #expect(older.fullDiskAccess == false)
        #expect(older.sizing == SizingState())
        #expect(older.notificationsAllowed == nil)
        let newer = try #require(
            AppHealthState.decode(
                #"{"added":[1],"notificationsAllowed":"sometimes","historyPaused":true,"sizing":{"pause":"solarFlare","stuckWalks":2,"backlog":{"since":5,"extra":1}}}"#
            ))
        #expect(newer.sizing?.pause == .unknown)
        #expect(newer.sizing?.stuckWalks == 2)
        #expect(newer.sizing?.backlog?.since == 5)
        #expect(newer.notificationsAllowed == nil)
        #expect(newer.historyPaused == true)
        var input = healthy()
        input.state = newer
        #expect(check(input, .sizingPause)?.message == "Folder measuring is paused.")
        #expect(AppHealthState.decode("[]") == nil)
        input.state = AppHealthState()
        input.stateUnreadable = true
        #expect(check(input, .appState)?.severity == .notice)
    }

    @Test(arguments: [SizingPause.lowBattery, .lowPowerMode, .heat])
    func powerAndHeatPausesAreNotices(pause: SizingPause) {
        let input = behind(pause: pause)
        #expect(check(input, .sizingPause)?.message == "Folder measuring is paused because \(pause.reason).")
        #expect(Health.evaluate(input).status == .notice)
        #expect(check(input, .folderMeasurements)?.action == nil)
    }

    @Test func aCPUPauseIsANoticeUntilRocheFallsBehind() {
        var input = healthy()
        input.state.sizing = SizingState(pause: .cpu, backlog: Backlog())
        #expect(check(input, .sizingPause)?.severity == .notice)
        // An event storm under the pause, as in the gaps of 2026-12-25.
        let storm = behind(pause: .cpu)
        #expect(check(storm, .sizingPause)?.severity == .problem)
        #expect(
            check(storm, .sizingPause)?.message
                == "Roche paused folder measuring for up to an hour to limit its own CPU use, so it can't say what's using your disk."
        )
        #expect(check(storm, .folderMeasurements)?.severity == .notice)
        #expect(Health.evaluate(storm).menuAttention.map(\.id) == [.sizingPause, .folderMeasurements])
    }

    @Test func aDatabaseThatDoesNotSayNeedsManyEventsAndNothingMeasured() {
        func severity(events: Int, age: TimeInterval?) -> HealthSeverity? {
            var input = healthy()
            input.state.sizing = nil
            input.recentEvents = events
            input.lastMeasurement = age.map { now - $0 }
            return check(input, .folderMeasurements)?.severity
        }
        #expect(severity(events: 999, age: 7200) == .ok)
        #expect(severity(events: 1000, age: 1800) == .ok)
        #expect(severity(events: 1000, age: 1801) == .problem)
        #expect(severity(events: 1000, age: nil) == .problem)
    }

    @Test func lowDiskDoesNotHideWhatTheAppCanStillSee() {
        var input = behind()
        input.state.historyPaused = true
        input.lastMemorySample = now - 3600
        #expect(check(input, .folderMeasurements)?.severity == .problem)
        #expect(check(input, .memorySamples)?.severity == .problem)
        input.fromDatabase = true
        #expect(Health.evaluate(input).attention.map(\.id) == [.history])
    }

    @Test func stuckFoldersAndStoppedMeasuring() {
        #expect(severity(.stuckFolders) { $0.setAsideFolders = 0 } == .ok)
        #expect(severity(.stuckFolders) { $0.setAsideFolders = 1 } == .notice)
        var input = healthy()
        input.state.sizing = SizingState(backlog: Backlog(since: now - 600), stuckWalks: 3, stopped: true)
        #expect(check(input, .stuckFolders)?.severity == .problem)
        #expect(check(input, .folderMeasurements)?.severity == .notice)
        #expect(Health.evaluate(input).menuAttention.first?.id == .stuckFolders)
        input = healthy()
        input.setAsideFolders = 2
        #expect(Health.evaluate(input).menuAttention.isEmpty)
    }

    @Test func permissionsAreReportedButNotRepeatedInTheMenu() {
        var input = healthy()
        input.state.fullDiskAccess = false
        input.state.notificationsAllowed = false
        let report = Health.evaluate(input)
        #expect(check(input, .fullDiskAccess)?.severity == .notice)
        #expect(check(input, .notifications)?.severity == .problem)
        #expect(report.menuAttention.isEmpty)
        #expect(report.attention.map(\.id) == [.notifications, .fullDiskAccess])
    }

    @Test func whatTheAppHasNotSaidIsNotReported() {
        var input = healthy()
        input.state = AppHealthState()
        #expect(check(input, .fullDiskAccess) == nil)
        #expect(check(input, .notifications) == nil)
        #expect(check(input, .sizingPause) == nil)
        #expect(Health.evaluate(input).status == .ok)
    }

    @Test func pausedHistoryReplacesTheStaleChecks() {
        var input = healthy()
        input.fromDatabase = true
        input.state.historyPaused = true
        input.lastMemorySample = now - 3600
        input.lastDiskSample = now - 3600
        input.lastMeasurement = now - 3600
        #expect(Health.evaluate(input).attention.map(\.id) == [.history])
        // An app that never said: under 1 GB free and nothing new means the same.
        input.state.historyPaused = nil
        input.diskAvailableBytes = 999_999_999
        #expect(Health.evaluate(input).attention.map(\.id) == [.history])
        input.diskAvailableBytes = 1_000_000_000
        #expect(check(input, .memorySamples)?.severity == .problem)
    }

    @Test func anAppThatIsNotRunningIsOneProblemNotMany() {
        var input = healthy()
        input.app = .notRunning
        input.lastMemorySample = now - 86_400
        input.lastDiskSample = nil
        input.lastMeasurement = nil
        input.state.notificationsAllowed = false
        let report = Health.evaluate(input)
        #expect(report.attention.map(\.id) == [.app])
        #expect(report.status == .problem)
    }

    @Test func theDatabaseIsChecked() {
        #expect(severity(.databaseSize) { $0.database.bytes = 100_000_000 } == .ok)
        #expect(severity(.databaseSize) { $0.database.bytes = 100_000_001 } == .notice)
        #expect(severity(.databaseIntegrity) { $0.database.integrityProblems = ["row missing"] } == .problem)
        #expect(severity(.databaseSchema) { $0.database.schemaVersion = Store.latestSchemaVersion - 1 } == .notice)
        #expect(severity(.databaseSchema) { $0.database.schemaVersion = Store.latestSchemaVersion + 1 } == .problem)
        var input = healthy()
        input.database = DatabaseHealth(exists: true, error: "not a database", damaged: true)
        input.historyRead = false
        #expect(Health.evaluate(input).attention.map(\.id) == [.databaseIntegrity])
        #expect(check(input, .databaseIntegrity)?.action?.contains("move roche.sqlite aside") == true)
        input.database = DatabaseHealth(exists: true, error: "database is locked")
        #expect(check(input, .databaseIntegrity)?.action == nil)
        #expect(check(input, .databaseIntegrity)?.message.contains("couldn't be opened: database is locked") == true)
        input.historyRead = true
        input.database = DatabaseHealth(exists: false)
        input.app = .notRunning
        #expect(Health.evaluate(input).attention.map(\.id) == [.app, .history])
    }
}

@Suite struct HealthInspectorTests {
    let now: TimeInterval = 1_000_000

    func inspect(_ url: URL, appStatus: HealthInput.AppStatus? = nil) async -> HealthInput {
        await HealthInspector.input(databaseURL: url, now: now, lastWake: nil, appStatus: appStatus)
    }

    @Test func aMissingDatabaseIsNotCreated() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appendingPathComponent("none/roche.sqlite")
        let input = await inspect(url)
        #expect(!input.database.exists)
        #expect(input.app == .notRunning)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test func aDamagedFileIsReportedAndLeftAlone() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        let junk = Data(String(repeating: "not a database ", count: 500).utf8)
        try junk.write(to: url)
        let input = await inspect(url)
        #expect(input.database.error != nil)
        #expect(input.database.damaged)
        #expect(try Data(contentsOf: url) == junk)
    }

    /// A database with a fresh sample of each kind, closed again.
    func recorded(at url: URL) async throws {
        let store = try Store(url: url)
        let memory = MemorySample(
            time: now - 30, pressure: .normal, swapInRate: 0, swapOutRate: 0, compressionRate: 0,
            decompressionRate: 0, pageInRate: 0, compressorBytes: 0, swapUsedBytes: 0, physicalBytes: 1)
        try await store.write(
            SampleBatch(
                memory: [memory],
                disk: [DiskSample(time: now - 30, availableBytes: 5, importantAvailableBytes: 5, totalBytes: 10)]))
    }

    func attention(_ url: URL) async -> [HealthCheck] {
        Health.evaluate(await inspect(url, appStatus: .running(since: now - 86_400))).attention
    }

    @Test func aCopyWithoutItsSidecarFilesIsNotCalledDamaged() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try await recorded(at: url)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        let input = await inspect(url)
        #expect(input.database.error == nil)
        #expect(input.app == .running(since: nil))
    }

    @Test func unreadableStateIsFlaggedAndFutureSamplesDoNotMeanRunning() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try await recorded(at: url)
        try await Store(url: url).setState(AppHealthState.stateKey, "not json")
        #expect(await inspect(url).stateUnreadable)
        let earlier = await HealthInspector.input(databaseURL: url, now: now - 3600, lastWake: nil, appStatus: nil)
        #expect(earlier.app == .notRunning)
    }

    @Test func aNewerSchemaIsTheOnlyThingReported() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try await recorded(at: url)
        do {
            let database = try SQLiteDatabase(path: url.path)
            try database.setUserVersion(Migrations.all.count + 1)
            try database.execute("DROP TABLE disk_samples")
        }
        #expect(await attention(url).map(\.id) == [.databaseSchema])
    }

    @Test func anEmptyFileHasNoHistoryAndIsNotDamaged() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try Data().write(to: url)
        let checks = await attention(url)
        #expect(checks.contains { $0.id == .history && $0.message == "There's no history yet." })
        #expect(!checks.contains { $0.id == .databaseIntegrity })
    }

    @Test func aFailurePartWayKeepsWhatWasReadAndDoesNotSuggestMovingTheFile() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        try await recorded(at: url)
        try SQLiteDatabase(path: url.path).execute("DROP TABLE bucket_sizes")
        let input = await inspect(url)
        #expect(input.lastMemorySample == now - 30)
        #expect(input.historyRead)
        #expect(!input.database.damaged)
        let check = Health.evaluate(input).checks.first { $0.id == .databaseIntegrity }
        #expect(check?.severity == .problem)
        #expect(check?.action == nil)
    }

    @Test func readsHistoryAndStateWithoutChangingThem() async throws {
        let directory = try TemporaryDirectory()
        let url = directory.file("roche.sqlite")
        do {
            let store = try Store(url: url)
            var quarantine = SizingQuarantine()
            quarantine.add("/a", at: now - 100)
            quarantine.add("/b", at: now - 8 * 86_400)
            try await store.setState(
                "sizing.quarantine", String(decoding: try JSONEncoder().encode(quarantine), as: UTF8.self))
            let state = AppHealthState(sizing: SizingState(pause: .heat), fullDiskAccess: false)
            try await store.setState(
                AppHealthState.stateKey, String(decoding: try JSONEncoder().encode(state), as: UTF8.self))
            try await store.write(
                SampleBatch(
                    disk: [DiskSample(time: now - 60, availableBytes: 5, importantAvailableBytes: 5, totalBytes: 10)],
                    bucketSizes: [BucketSize(time: now - 7200, path: "/a/b", bytes: 1, status: .ok)],
                    bucketEvents: [BucketEventCount(hour: (now / 3600).rounded(.down) * 3600, path: "/a/b", events: 2)]
                ))
        }
        let input = await inspect(url)
        #expect(input.app == .running(since: nil))
        #expect(input.lastDiskSample == now - 60)
        #expect(input.lastMemorySample == nil)
        #expect(input.diskAvailableBytes == 5)
        #expect(input.lastMeasurement == now - 7200)
        #expect(input.recentEvents == 2)
        #expect(input.fromDatabase)
        #expect(input.state.sizing?.pause == .heat)
        #expect(input.state.fullDiskAccess == false)
        #expect(input.setAsideFolders == 1)
        #expect(input.database.integrityProblems == [])
        #expect(input.database.schemaVersion == Store.latestSchemaVersion)
        let known = await inspect(url, appStatus: .notRunning)
        #expect(known.app == .notRunning)
        let reader = try Store(readingOnly: url)
        await #expect(throws: (any Error).self) { try await reader.setState("a", "b") }
    }
}

/// Situations from real history, run through the tracker that decides whether Roche is behind.
@Suite struct BacklogTests {
    let now: TimeInterval = 1_000_000

    /// A folder last sized `sized` seconds ago that took `took` seconds, with `events` since, the first `changed`
    /// seconds ago.
    func add(
        _ tracker: inout BucketTracker, _ path: String, sized: TimeInterval?, took: TimeInterval = 0.01,
        events: Int, changed: TimeInterval
    ) {
        if let sized { tracker.sized(path, at: now - sized, elapsed: took) }
        tracker.record(events: [path: events], at: now - changed)
    }

    @Test func anIdleNightWithOneSlowWalkIsNotBehind() {
        var tracker = BucketTracker()
        // A large folder due long ago, still being walked a slice at a time, with little happening in it.
        add(&tracker, "/slow", sized: 10 * 3600, took: 20, events: 300, changed: 9 * 3600)
        for i in 0..<20 { add(&tracker, "/quick/\(i)", sized: 120, events: 10, changed: 60) }
        #expect(!tracker.isBehind(now: now, awakeSince: now - 86_400))
    }

    @Test func oneTrivialMeasurementDoesNotHideBusyFoldersWaiting() {
        var tracker = BucketTracker()
        add(&tracker, "/trivial", sized: 10, events: 1, changed: 5)
        add(&tracker, "/build/a", sized: 7200, events: 40_000, changed: 7000)
        add(&tracker, "/build/b", sized: nil, events: 20_000, changed: 3600)
        #expect(tracker.isBehind(now: now, awakeSince: now - 86_400))
        // Measuring them catches up.
        tracker.sized("/build/a", at: now, elapsed: 1)
        tracker.sized("/build/b", at: now, elapsed: 1)
        #expect(!tracker.isBehind(now: now, awakeSince: now - 86_400))
    }

    @Test func waitingIsCountedFromWhenAFolderIsDueAndWhileAwake() {
        var tracker = BucketTracker()
        // Due again five minutes after its last sizing, so half an hour late at 35 minutes.
        add(&tracker, "/a", sized: 35 * 60, events: 5000, changed: 34 * 60)
        #expect(!tracker.isBehind(now: now, awakeSince: nil))
        #expect(tracker.isBehind(now: now + 1, awakeSince: nil))
        // A night asleep doesn't count.
        #expect(!tracker.isBehind(now: now + 8 * 3600, awakeSince: now + 8 * 3600 - 60))
    }

    @Test func behindNeedsManyEventsAndHalfOfThem() {
        func behind(waiting: Int, others: Int) -> Bool {
            var tracker = BucketTracker()
            add(&tracker, "/waiting", sized: 7200, events: waiting, changed: 7000)
            if others > 0 { add(&tracker, "/fresh", sized: 60, events: others, changed: 30) }
            return tracker.isBehind(now: now, awakeSince: nil)
        }
        #expect(!behind(waiting: 999, others: 0))
        #expect(behind(waiting: 1000, others: 1000))
        #expect(!behind(waiting: 1000, others: 1001))
    }

    @Test func foldersRocheWillNotSizeDoNotCountAndEventsRestoredFromTheDatabaseDo() {
        var tracker = BucketTracker()
        let hour = (now / 3600).rounded(.down) * 3600 - 7200
        tracker.restore([], events: [BucketEventCount(hour: hour, path: "/a", events: 5000)])
        #expect(tracker.isBehind(now: now, awakeSince: nil))
        #expect(!tracker.isBehind(now: now, awakeSince: nil) { $0 == "/a" })
    }
}
