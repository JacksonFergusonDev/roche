import Foundation
import Testing

@testable import RocheCore

@Suite struct GrowthReportTests {
    let home = "/Users/test"

    @Test func ranksBucketsByGrowthUsingEarliestAndLatestInWindow() {
        let sizes = [
            BucketSize(time: 0, path: "\(home)/Downloads", bytes: 10, status: .ok),
            BucketSize(time: 3000, path: "\(home)/Downloads", bytes: 15, status: .ok),
            BucketSize(time: 3600, path: "\(home)/Downloads", bytes: 30, status: .ok),
            BucketSize(time: 100, path: "\(home)/Library/Caches", bytes: 100, status: .unreadable),
            BucketSize(time: 3500, path: "\(home)/Library/Caches", bytes: 150, status: .ok),
            BucketSize(time: 200, path: "\(home)/.Trash", bytes: 50, status: .ok),
            BucketSize(time: 3400, path: "\(home)/.Trash", bytes: 0, status: .ok),
        ]
        let disk = [
            DiskSample(time: 0, availableBytes: 1000, importantAvailableBytes: 1000, totalBytes: 5000),
            DiskSample(time: 3600, availableBytes: 900, importantAvailableBytes: 900, totalBytes: 5000),
        ]
        let report = GrowthReport.compute(window: 3600, now: 3600, sizes: sizes, disk: disk)
        #expect(report.buckets.map(\.path) == ["\(home)/Library/Caches", "\(home)/Downloads", "\(home)/.Trash"])
        #expect(report.buckets.map(\.change) == [50, 20, -50])
        #expect(report.explained == 70)
        #expect(report.freeDrop == 100)
        #expect(report.unreadable == ["\(home)/Library/Caches"])
    }

    func disk(_ start: UInt64, _ end: UInt64) -> [DiskSample] {
        [
            DiskSample(time: 0, availableBytes: start, importantAvailableBytes: start, totalBytes: 5000),
            DiskSample(time: 3600, availableBytes: end, importantAvailableBytes: end, totalBytes: 5000),
        ]
    }

    @Test func aFolderCreatedInTheWindowGrewFromZeroWithOneSample() {
        let sizes = [
            BucketSize(time: 4000, path: "/new", bytes: 70, status: .ok, created: 3000),
            // First measured in the window but older than it: no evidence of growth.
            BucketSize(time: 4000, path: "/old", bytes: 80, status: .ok, created: 100),
            BucketSize(time: 4000, path: "/unknown", bytes: 90, status: .ok),
            // An update replaces an app bundle with a new folder.
            BucketSize(time: 4000, path: "/Applications/A.app", bytes: 60, status: .ok, created: 3000),
        ]
        let report = GrowthReport.compute(window: 3600, now: 5000, sizes: sizes, disk: [])
        #expect(report.buckets == [BucketGrowth(path: "/new", startBytes: 0, endBytes: 70)])
        // Outside the window it was created in, one sample says nothing.
        #expect(GrowthReport.compute(window: 3600, now: 7000, sizes: sizes, disk: []).buckets.isEmpty)
    }

    @Test func aNewFolderCountsFromZeroEvenWhenFirstMeasuredPartWayThrough() {
        let sizes = [
            BucketSize(time: 100, path: "/new", bytes: 30, status: .ok, created: 90),
            BucketSize(time: 3000, path: "/new", bytes: 70, status: .ok),
        ]
        let report = GrowthReport.compute(window: 3600, now: 3600, sizes: sizes, disk: disk(100, 30))
        #expect(report.buckets == [BucketGrowth(path: "/new", startBytes: 0, endBytes: 70)])
    }

    @Test func aDeletedFolderCountsAsEmpty() {
        let sizes = [
            BucketSize(time: 100, path: "/new", bytes: 70, status: .ok, created: 90),
            BucketSize(time: 3000, path: "/new", bytes: 0, status: .missing),
            BucketSize(time: 100, path: "/old", bytes: 50, status: .ok),
            BucketSize(time: 3000, path: "/old", bytes: 0, status: .missing),
        ]
        let report = GrowthReport.compute(window: 3600, now: 3600, sizes: sizes, disk: [])
        #expect(report.buckets.map(\.path) == ["/new", "/old"])
        #expect(report.buckets.map(\.change) == [0, -50])
    }

    @Test func aDeletedFolderIsSubtractedFromItsLastSizeBeforeTheWindow() {
        let root = "/Users/x/code/app/.claude/worktrees"
        let sizes = [
            BucketSize(time: 100, path: "\(root)/old/target", bytes: 40_000_000_000, status: .ok),
            BucketSize(time: 5000, path: "\(root)/old/target", bytes: 0, status: .missing),
            BucketSize(time: 5000, path: "\(root)/new/target", bytes: 30_000_000_000, status: .ok, created: 4500),
        ]
        let report = GrowthReport.compute(window: 3600, now: 7200, sizes: sizes, disk: disk(100, 80))
        #expect(report.buckets.map(\.change) == [-10_000_000_000])
        #expect(report.meaningful.isEmpty)
    }

    @Test func aShrunkOuterFolderStaysBesideAnInnerOneThatGrew() {
        let outer = BucketGrowth(path: "/p", startBytes: 50, endBytes: 10)
        let inner = BucketGrowth(path: "/p/target", startBytes: 0, endBytes: 8)
        #expect(GrowthReport.removingNested([outer, inner]) == [outer, inner])
    }

    @Test func gainingAccessIsNotGrowth() {
        let sizes = [
            BucketSize(time: 100, path: "/a", bytes: 0, status: .unreadable),
            BucketSize(time: 200, path: "/a", bytes: 45, status: .ok),
            BucketSize(time: 100, path: "/b", bytes: 0, status: .unreadable),
            BucketSize(time: 200, path: "/b", bytes: 45, status: .unreadable),
            BucketSize(time: 100, path: "/c", bytes: 0, status: .unreadable),
            BucketSize(time: 200, path: "/c", bytes: 45, status: .ok),
            BucketSize(time: 300, path: "/c", bytes: 50, status: .ok),
        ]
        let report = GrowthReport.compute(window: 3600, now: 400, sizes: sizes, disk: [])
        #expect(report.buckets == [BucketGrowth(path: "/c", startBytes: 45, endBytes: 50)])
    }

    @Test func theBestWindowIsScoredByTheFoldersItWouldName() {
        // In the last hour one folder grew 5 GB. Over 3 hours, many tiny ones add up to more.
        var sizes = [
            BucketSize(time: 82_800, path: "/big", bytes: 0, status: .ok),
            BucketSize(time: 86_400, path: "/big", bytes: 5_000_000_000, status: .ok),
        ]
        for index in 0..<200 {
            sizes.append(BucketSize(time: 76_000, path: "/t\(index)", bytes: 0, status: .ok))
            sizes.append(BucketSize(time: 86_000, path: "/t\(index)", bytes: 90_000_000, status: .ok))
        }
        let disk = [(76_000.0, 100), (82_800, 82), (86_400, 70)].map { time, free in
            DiskSample(
                time: time, availableBytes: UInt64(free) * 1_000_000_000, importantAvailableBytes: 0,
                totalBytes: 500_000_000_000)
        }
        #expect(GrowthReport.best(now: 86_400, sizes: sizes, disk: disk).window == 3600)
    }

    @Test func aNewInnerFolderSurvivesAnOuterOneThatDidNotGrow() {
        let outer = BucketGrowth(path: "/p", startBytes: 100, endBytes: 100)
        let inner = BucketGrowth(path: "/p/x/target", startBytes: 0, endBytes: 90)
        #expect(GrowthReport.removingNested([outer, inner]).map(\.path) == ["/p/x/target"])
    }

    @Test func nestedBucketsAreNotCountedTwice() {
        let outer = BucketGrowth(path: "/a", startBytes: 0, endBytes: 100)
        let inner = BucketGrowth(path: "/a/b", startBytes: 0, endBytes: 90)
        #expect(GrowthReport.removingNested([outer, inner]).map(\.path) == ["/a/b"])
        let smallInner = BucketGrowth(path: "/a/b", startBytes: 0, endBytes: 10)
        #expect(GrowthReport.removingNested([outer, smallInner]).map(\.path) == ["/a"])
    }

    @Test func nestedRemovalMatchesTheDirectRuleOnTrickyPaths() {
        // The direct quadratic rule the sorted version must agree with.
        func reference(_ buckets: [BucketGrowth]) -> [BucketGrowth] {
            var result = buckets
            for outer in buckets {
                let inner = buckets.filter { $0.path != outer.path && $0.path.hasPrefix(outer.path + "/") }
                guard !inner.isEmpty else { continue }
                let innerGrowth = inner.map(\.change).filter { $0 > 0 }.reduce(0, +)
                if innerGrowth > 0, outer.change < 0 {
                    result.removeAll { b in inner.contains { $0.path == b.path && $0.change <= 0 } }
                } else if innerGrowth > 0, Double(innerGrowth) >= Double(outer.change) * 0.8 {
                    result.removeAll { $0.path == outer.path }
                } else {
                    result.removeAll { b in inner.contains { $0.path == b.path } }
                }
            }
            return result
        }
        // Siblings that sort between a folder and its children ("/a b", "/a-x", "/a.x") and a deep chain.
        let paths = ["/a", "/a b", "/a-x", "/a.x", "/a/b", "/a/b/c", "/a/bc", "/a/b/c/d", "/z", "/z/é", "/zz"]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let buckets = paths.shuffled(using: &generator).map {
                BucketGrowth(path: $0, startBytes: 100, endBytes: UInt64.random(in: 0...300, using: &generator))
            }
            #expect(GrowthReport.removingNested(buckets) == reference(buckets))
        }
    }

    @Test func bestWindowPrefersTheShortestThatExplainsTheDrop() {
        // 20 GB written in the last hour; nothing before.
        let sizes = [
            BucketSize(time: 0, path: "/d", bytes: 0, status: .ok),
            BucketSize(time: 82_800, path: "/d", bytes: 0, status: .ok),
            BucketSize(time: 86_400, path: "/d", bytes: 20, status: .ok),
        ]
        let disk = [
            DiskSample(time: 0, availableBytes: 100, importantAvailableBytes: 100, totalBytes: 500),
            DiskSample(time: 82_800, availableBytes: 100, importantAvailableBytes: 100, totalBytes: 500),
            DiskSample(time: 86_400, availableBytes: 80, importantAvailableBytes: 80, totalBytes: 500),
        ]
        #expect(GrowthReport.best(now: 86_400, sizes: sizes, disk: disk).window == 3600)
    }

    @Test(arguments: [
        ("/Users/x/Library/Developer/CoreSimulator", "CoreSimulator"),
        ("/Users/x/Downloads", "Downloads"),
        ("/Users/x/code/app/node_modules", "app/node_modules"),
        ("/Users/x/Library/Caches/com.apple.Safari", "Caches/com.apple.Safari"),
        ("/Users/x/.cargo/registry", ".cargo/registry"),
        ("/Users/x/.Trash", "x/.Trash"),
    ])
    func displayNames(path: String, name: String) {
        #expect(BucketNaming.displayName(path) == name)
    }

    @Test func homeAbbreviation() {
        #expect(BucketNaming.abbreviate("/Users/x/Downloads", home: "/Users/x") == "~/Downloads")
        #expect(BucketNaming.abbreviate("/Library/Caches", home: "/Users/x") == "/Library/Caches")
        #expect(BucketNaming.expand("~/Downloads", home: "/Users/x") == "/Users/x/Downloads")
    }
}

@Suite struct WorktreeRollupTests {
    func grew(_ path: String, _ bytes: UInt64) -> BucketSize {
        BucketSize(time: 100, path: path, bytes: bytes, status: .ok, created: 90)
    }

    func report(_ sizes: [BucketSize]) -> GrowthReport {
        GrowthReport.compute(window: 3600, now: 200, sizes: sizes, disk: [])
    }

    @Test func siblingWorktreesReadAsOneCause() {
        let root = "/Users/x/code/app"
        let result = report([
            grew("\(root)/.claude/worktrees/one/target", 30),
            grew("\(root)/.claude/worktrees/two/target", 20),
            grew("\(root)/.claude/worktrees/two/web/node_modules", 5),
            grew("\(root)/.other/worktrees/three/target", 4),
            grew("\(root)/target", 9),
            grew("/Users/x/Downloads", 40),
        ])
        #expect(result.buckets.map(\.displayName) == ["app worktrees", "Downloads", "app/target"])
        #expect(result.buckets[0].change == 59)
        #expect(result.buckets[0].folders == 4)
        // Reveal points at the folder that holds most of the growth.
        #expect(result.buckets[0].path == "\(root)/.claude/worktrees")
        #expect(result.explained == 108)
    }

    @Test func aSingleWorktreeKeepsItsOwnFolderAsThePath() {
        let path = "/Users/x/code/app/.claude/worktrees/one/target"
        let result = report([grew(path, 30)])
        #expect(result.buckets.map(\.path) == [path])
        #expect(result.buckets.map(\.displayName) == ["app worktrees"])
    }

    @Test func netChangeCountsShrinkingWorktreesAndNestedBucketsCountOnce() {
        let root = "/Users/x/code/app"
        let sizes = [
            // The project folder itself includes its worktrees.
            BucketSize(time: 0, path: root, bytes: 100, status: .ok),
            BucketSize(time: 100, path: root, bytes: 130, status: .ok),
            grew("\(root)/.claude/worktrees/new/target", 40),
            BucketSize(time: 0, path: "\(root)/.claude/worktrees/old/target", bytes: 10, status: .ok),
            BucketSize(time: 100, path: "\(root)/.claude/worktrees/old/target", bytes: 0, status: .missing),
        ]
        let result = report(sizes)
        #expect(result.buckets.map(\.displayName) == ["app worktrees"])
        #expect(result.explained == 30)
    }

    @Test(arguments: [
        ("/Users/x/.codex/worktrees/1a2b/app/target", "codex worktrees"),
        ("/Users/x/code/app/local/worktrees/mobile/target", "app worktrees"),
        ("/Users/x/worktrees/mobile/target", "Worktrees"),
        ("/Users/x/.tool/inner/worktrees/app/branch/target", "inner worktrees"),
    ])
    func worktreeNames(path: String, name: String) {
        #expect(WorktreeRollup.location(path)?.name == name)
    }

    @Test(arguments: ["/Users/x/code/app/target", "/Users/x/code/worktrees", "/worktrees"])
    func otherFoldersAreNotWorktrees(path: String) {
        #expect(WorktreeRollup.location(path) == nil)
    }
}

@Suite struct MessageTests {
    let gib: UInt64 = 1 << 30

    func app(_ name: String, _ gb: Double, up hour: Double? = nil, bundle: Bool = true) -> AlertApp {
        AlertApp(
            group: AppGroup(
                key: name, name: name, bundlePath: bundle ? "/Applications/\(name).app" : nil,
                footprintBytes: UInt64(gb * Double(gib)), processCount: 1, largestPID: 1),
            growth: hour.map { AppGrowth(change15m: nil, change60m: Int64($0 * Double(gib))) })
    }

    @Test func thrashingMessageMatchesTheSpecExample() {
        let alert = ThrashingAlert(
            time: 0, episodeStart: 0, pressure: .warning, swapRate: 50 * MB, physicalBytes: 16 * gib,
            apps: [app("Google Chrome", 9.1, up: 3.4), app("Xcode", 6.2, up: 0.1), app("Slack", 1.8)],
            topAppQuittable: true)
        let message = MessageWriter().message(for: alert)
        #expect(message.title == "Your Mac is short on memory")
        #expect(
            message.body
                == "macOS is swapping heavily, which is why things feel slow. Google Chrome 9.1 GB (up 3.4 GB in the last hour), Xcode 6.2 GB, Slack 1.8 GB."
        )
        #expect(message.actionTitles == ["Quit Google Chrome", "Show details", "Snooze 1 hour"])
        #expect(message.actions[0] == .quit(name: "Google Chrome", bundlePath: "/Applications/Google Chrome.app"))
    }

    @Test func aTopProcessThatCannotBeQuitOffersTheActivityMonitor() {
        let alert = ThrashingAlert(
            time: 0, episodeStart: 0, pressure: .critical, swapRate: 50 * MB, physicalBytes: 16 * gib,
            apps: [app("node", 12, bundle: false)], topAppQuittable: false)
        let message = MessageWriter(activityMonitorName: "NeoHtop").message(for: alert)
        #expect(
            message.body == "macOS is out of memory and swapping heavily, which is why things feel slow. node 12 GB.")
        #expect(message.actionTitles == ["Open NeoHtop", "Show details", "Snooze 1 hour"])
    }

    @Test func reminderSaysHowLong() {
        let alert = ThrashingAlert(
            time: 900, episodeStart: 0, pressure: .warning, swapRate: 50 * MB, physicalBytes: 16 * gib,
            apps: [app("Xcode", 6.2)], topAppQuittable: true, isReminder: true)
        #expect(MessageWriter().message(for: alert).body == "Still swapping heavily after 15 minutes. Xcode 6.2 GB.")
    }

    @Test func diskForecastMessage() {
        let alert = DiskAlert(
            time: 0, reason: .forecast,
            forecast: DiskForecast(
                time: 0, availableBytes: 14_000_000_000, totalBytes: 500_000_000_000, longSlope: -21e9 / 3600,
                shortSlope: nil),
            growth: GrowthReport(
                window: 3 * 3600,
                buckets: [
                    BucketGrowth(
                        path: "/Users/x/Library/Developer/CoreSimulator", startBytes: 0, endBytes: 14_000_000_000),
                    BucketGrowth(path: "/Users/x/Downloads", startBytes: 0, endBytes: 5_100_000_000),
                    BucketGrowth(path: "/Users/x/.Trash", startBytes: 100, endBytes: 0),
                ], freeDrop: 21_000_000_000),
            snapshotCount: 0)
        let message = MessageWriter().message(for: alert)
        #expect(message.title == "Your disk will be full in about 40 minutes")
        #expect(
            message.body
                == "14 GB free, falling about 21 GB an hour. Free space fell 21 GB in the last 3 hours. Most of it: CoreSimulator +14 GB, Downloads +5.1 GB."
        )
        #expect(message.actionTitles == ["Reveal CoreSimulator", "Show details", "Snooze 1 hour"])
    }

    func report(drop: Int64, _ changes: [(String, UInt64)]) -> GrowthReport {
        GrowthReport(
            window: 3 * 3600,
            buckets: changes.map { BucketGrowth(path: "/Users/x/\($0.0)", startBytes: 0, endBytes: $0.1) },
            freeDrop: drop)
    }

    func diskAlert(_ growth: GrowthReport) -> DiskAlert {
        DiskAlert(
            time: 0, reason: .floor,
            forecast: DiskForecast(
                time: 0, availableBytes: 6_200_000_000, totalBytes: 500_000_000_000, longSlope: nil, shortSlope: nil),
            growth: growth)
    }

    @Test func mostOfItNeedsHalfOfTheDrop() {
        let half = report(drop: 10_000_000_000, [("A", 5_000_000_000)])
        #expect(half.summary(namingFolders: true).last == "Most of it: A +5.0 GB.")
        let less = report(drop: 10_000_000_000, [("A", 4_900_000_000)])
        #expect(
            less.summary(namingFolders: true) == [
                "Free space fell 10 GB in the last 3 hours.", "Found growing: A +4.9 GB.",
                "Most of the drop isn't accounted for.",
            ])
        #expect(less.summary(namingFolders: false).last == "Most of the drop isn't accounted for.")
        #expect(!less.explainsMostOfDrop)
        // Only the three folders an alert names count toward half.
        let spread = report(
            drop: 10_000_000_000, [("A", 1 << 30), ("B", 1 << 30), ("C", 1 << 30), ("D", 4_000_000_000)])
        #expect(!spread.explainsMostOfDrop)
    }

    @Test func growthFarBeyondTheDropIsNotCalledMostOfIt() {
        let double = report(drop: 1_000_000_000, [("A", 2_000_000_000)])
        #expect(double.explainsMostOfDrop)
        let clones = report(drop: 1_000_000_000, [("A", 2_100_000_000)])
        #expect(!clones.explainsMostOfDrop)
        #expect(
            clones.summary(namingFolders: true) == [
                "Free space fell 1.0 GB in the last 3 hours.", "Found growing: A +2.1 GB.",
                "The folders grew more than free space fell, so not all of it may be new space.",
            ])
    }

    @Test func trivialGrowthIsDroppedAndNothingFoundIsSaidPlainly() {
        let alert = diskAlert(report(drop: 14_000_000_000, [("Caches", 1_000_000), ("OrbStack", 4_100)]))
        let message = MessageWriter().message(for: alert)
        #expect(
            message.body
                == "6.2 GB free of 500 GB. Free space fell 14 GB in the last 3 hours. Roche couldn't find which folders used the space."
        )
        #expect(message.actionTitles == ["Show details", "Snooze 1 hour"])
    }

    @Test func staleMeasurementsAreSaidRatherThanNotFound() {
        var nothing = report(drop: 14_000_000_000, [])
        nothing.unmeasured = true
        #expect(
            MessageWriter().message(for: diskAlert(nothing)).body
                == "6.2 GB free of 500 GB. Free space fell 14 GB in the last 3 hours. Roche hasn't measured folders recently, so it can't say what used the space."
        )
        // Beside a note that already says so, the caption neither repeats it nor claims to have looked.
        #expect(
            nothing.summary(namingFolders: false, notedElsewhere: true) == [
                "Free space fell 14 GB in the last 3 hours."
            ]
        )

        var partial = report(drop: 10_000_000_000, [("A", 8_000_000_000)])
        partial.unmeasured = true
        #expect(
            partial.summary(namingFolders: true).suffix(2) == [
                "Most of it: A +8.0 GB.", "Roche hasn't measured folders recently, so this may be out of date.",
            ])

        var small = report(drop: 0, [])
        small.unmeasured = true
        #expect(small.summary(namingFolders: true) == ["Roche hasn't measured folders recently."])
    }

    @Test func theEngineMarksReportsWhileMeasuringIsBehind() {
        var engine = MonitorEngine()
        #expect(engine.bestGrowthReport(now: 1000).unmeasured == false)
        engine.behind = true
        #expect(engine.bestGrowthReport(now: 1000).unmeasured == true)
        #expect(engine.growthReport(window: 3600, now: 1000).unmeasured == true)
    }

    @Test func withoutADropNothingIsClaimedToExplainIt() {
        let grown = diskAlert(report(drop: 0, [("A", 2_000_000_000), ("B", 50_000_000)]))
        #expect(
            MessageWriter().message(for: grown).body == "6.2 GB free of 500 GB. Grew in the last 3 hours: A +2.0 GB.")
        #expect(report(drop: -5, [("A", 1000)]).summary(namingFolders: true).isEmpty)
        // A small drop still names smaller folders.
        #expect(report(drop: 400_000_000, [("A", 30_000_000)]).meaningful.count == 1)
    }

    @Test func diskFloorMessageMentionsSnapshots() {
        let alert = DiskAlert(
            time: 0, reason: .floor,
            forecast: DiskForecast(
                time: 0, availableBytes: 6_200_000_000, totalBytes: 500_000_000_000, longSlope: nil, shortSlope: nil),
            snapshotCount: 3)
        let message = MessageWriter().message(for: alert)
        #expect(message.title == "Your disk is almost full (6.2 GB left)")
        #expect(
            message.body
                == "6.2 GB free of 500 GB. Time Machine holds 3 local snapshots, which can keep deleted files' space in use."
        )
        #expect(message.actionTitles == ["Show details", "Snooze 1 hour"])
    }
}

@Suite struct EnginePolicyTests {
    func memory(_ t: Double, swap: Double, pressure: PressureLevel = .warning) -> MemorySample {
        MemorySample(time: t, pressure: pressure, swapInRate: swap, swapOutRate: 0)
    }

    @Test func snoozeSilencesThenRemindersResume() {
        var engine = MonitorEngine()
        engine.snooze(.thrashing, until: 600)
        var alerts: [Alert] = []
        for t in stride(from: 0.0, to: 1800, by: 5) { alerts += engine.ingest(memory(t, swap: 80 * MB)) }
        // Snoozed until 600, then one alert; then a reminder 15 minutes later.
        #expect(alerts.map(\.time) == [600, 1500])
    }

    @Test func newEpisodeNotifiesAgain() {
        var engine = MonitorEngine()
        var alerts: [Alert] = []
        for t in stride(from: 0.0, to: 120, by: 5) { alerts += engine.ingest(memory(t, swap: 80 * MB)) }
        for t in stride(from: 120.0, to: 600, by: 5) { alerts += engine.ingest(memory(t, swap: 0, pressure: .normal)) }
        #expect(engine.thrashing.state != .thrashing)
        for t in stride(from: 600.0, to: 700, by: 5) { alerts += engine.ingest(memory(t, swap: 80 * MB)) }
        #expect(alerts.count == 2)
    }

    @Test func anOldSizeStaysUntilTheFolderIsSeenAgain() {
        var engine = MonitorEngine()
        let day = 86_400.0
        engine.ingest([BucketSize(time: 0, path: "/a", bytes: 40, status: .ok)])
        engine.ingest([BucketSize(time: 3 * day, path: "/b", bytes: 1, status: .ok)])
        engine.ingest([BucketSize(time: 3 * day, path: "/a", bytes: 0, status: .missing)])
        #expect(engine.growthReport(window: 3600, now: 3 * day).buckets.map(\.change) == [-40])
    }

    @Test func aClockThatJumpedAheadAndBackDoesNotStopTheTrimming() {
        var engine = MonitorEngine()
        let hour = 3600.0
        func size(_ time: Double, _ bytes: UInt64) -> BucketSize {
            BucketSize(time: time, path: "/a", bytes: bytes, status: .ok)
        }
        engine.ingest([BucketSize(time: 1_000_000 * hour, path: "/b", bytes: 1, status: .ok)])
        engine.ingest([size(100 * hour, 10)])
        engine.ingest([size(101 * hour, 20)])
        engine.ingest([size(130 * hour, 30)])
        // A window wide enough to see everything kept: the 10 is gone, so it starts from the 20.
        let report = engine.growthReport(window: 200 * hour, now: 130 * hour)
        #expect(report.buckets.first { $0.path == "/a" }?.startBytes == 20)
    }

    @Test func settingsChangesReachTheDetectors() {
        var engine = MonitorEngine()
        var settings = RocheSettings()
        settings.thrashing.swapRate = 500 * MB
        engine.settings = settings
        var alerts: [Alert] = []
        for t in stride(from: 0.0, to: 300, by: 5) { alerts += engine.ingest(memory(t, swap: 80 * MB)) }
        #expect(alerts.isEmpty)
    }

    @Test func settingsDecodeFillsMissingFields() throws {
        let settings = RocheSettings.decode(Data(#"{"activityMonitorBundleID":"com.apple.ActivityMonitor"}"#.utf8))
        #expect(settings.activityMonitorBundleID == "com.apple.ActivityMonitor")
        #expect(settings.thrashing == ThrashingThresholds())
        #expect(RocheSettings.decode(Data("garbage".utf8)) == RocheSettings())
        let roundTrip = RocheSettings.decode(try JSONEncoder().encode(RocheSettings()))
        #expect(roundTrip == RocheSettings())
    }
}

@Suite struct CleanupHintTests {
    @Test func generalCleanupHintsUseTheCacheCatalogForToolStorage() {
        #expect(
            CleanupHints.command(for: "/Users/x/Library/Developer/CoreSimulator") == "xcrun simctl delete unavailable")
        #expect(CleanupHints.command(for: "/Users/x/Library/Caches/Homebrew/") == nil)
        #expect(CleanupHints.command(for: "/Users/x/Downloads") == nil)
    }
}

@Suite struct RestartTests {
    func disk(_ t: Double, free: Double) -> DiskSample {
        DiskSample(
            time: t, availableBytes: UInt64(free), importantAvailableBytes: UInt64(free), totalBytes: UInt64(500 * GB))
    }

    @Test func restoredDiskMemorySuppressesTheRepeatAlert() throws {
        var first = MonitorEngine()
        #expect(first.ingest(disk(0, free: 20 * GB)).count == 1)
        let memory = try #require(first.diskMemory)

        var restarted = MonitorEngine()
        restarted.restore(memory, now: 600)
        #expect(restarted.ingest(disk(600, free: 20 * GB)).isEmpty)
        // A much lower floor still notifies.
        #expect(restarted.ingest(disk(1200, free: 9 * GB)).count == 1)
    }

    @Test func staleMemoryIsIgnored() throws {
        var first = MonitorEngine()
        _ = first.ingest(disk(0, free: 20 * GB))
        var restarted = MonitorEngine()
        restarted.restore(try #require(first.diskMemory), now: 2 * 86_400)
        #expect(restarted.ingest(disk(2 * 86_400, free: 20 * GB)).count == 1)
    }
}

@Test func restampingKeepsEpisodeLength() {
    let alert = Alert.thrashing(
        ThrashingAlert(
            time: 1000, episodeStart: 700, pressure: .warning, swapRate: 0, physicalBytes: 0, apps: [],
            topAppQuittable: false))
    guard case .thrashing(let moved) = alert.restamped(to: 5000) else { return }
    #expect(moved.time == 5000)
    #expect(moved.episodeStart == 4700)
}
