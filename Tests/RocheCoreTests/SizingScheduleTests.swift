import Foundation
import Synchronization
import Testing

@testable import RocheCore

/// A clock that only moves when a fake walk does work.
final class FakeClock: Sendable {
    private let instant = Mutex(ContinuousClock().now)
    var now: ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(_ duration: Duration) { instant.withLock { $0 = $0.advanced(by: duration) } }
}

/// A walk that needs a fixed amount of work.
struct FakeWalk: ResumableWalk {
    let path: String
    let clock: FakeClock
    var left: Duration
    var spent: Duration = .zero

    init(path: String, clock: FakeClock, work: Duration) {
        self.path = path
        self.clock = clock
        left = work
    }

    mutating func run(until deadline: ContinuousClock.Instant?, progress: SizingProgress?) -> Bool {
        let slice = deadline.map { min(left, max(.zero, $0 - clock.now)) } ?? left
        clock.advance(slice)
        left -= slice
        spent += slice
        return left == .zero
    }
}

@Suite struct SizingPassTests {
    let budget = Duration.milliseconds(250)

    func entry(sized: Bool, elapsed: TimeInterval) -> BucketTracker.Entry {
        BucketTracker.Entry(lastSized: sized ? 0 : nil, lastElapsed: elapsed, eventsSinceSized: 1)
    }

    func pass(_ plan: SizingPlan, active: [FakeWalk] = [], clock: FakeClock, work: [String: Duration])
        -> SizingPass.Outcome<FakeWalk>
    {
        SizingPass.run(
            plan: plan, active: active, budget: budget, maximumWalks: 8, progress: SizingProgress(),
            now: { clock.now }
        ) { FakeWalk(path: $0, clock: clock, work: work[$0] ?? .milliseconds(10)) }
    }

    @Test func thePlanSplitsNewQuickAndSlowFolders() {
        let entries = [
            "/new": entry(sized: false, elapsed: 0), "/quick": entry(sized: true, elapsed: 0.01),
            "/slow": entry(sized: true, elapsed: 0.1), "/deferred": entry(sized: true, elapsed: 0.01),
            "/walking": entry(sized: false, elapsed: 0),
        ]
        let plan = SizingPlan(
            due: ["/new", "/quick", "/slow", "/deferred", "/walking"], walking: ["/walking"], entries: entries,
            budget: budget, deferredQuick: ["/deferred"])
        #expect(plan.new == ["/new"])
        #expect(plan.quick == ["/quick"])
        #expect(plan.again == ["/slow", "/deferred"])
        #expect(plan.newWalks == ["/walking"])
    }

    @Test func newFoldersAndMeasuredFoldersEachGetHalf() {
        let clock = FakeClock()
        var entries = ["/new": entry(sized: false, elapsed: 0)]
        for index in 0..<100 { entries["/old\(index)"] = entry(sized: true, elapsed: 0.01) }
        let plan = SizingPlan(
            due: entries.keys.sorted(), walking: [], entries: entries, budget: budget, deferredQuick: [])
        let start = clock.now
        let outcome = pass(plan, clock: clock, work: ["/new": .seconds(30)])
        #expect(clock.now - start <= budget + .milliseconds(10))
        #expect(outcome.unfinished.map(\.path) == ["/new"])
        #expect(outcome.unfinished.first?.spent == budget / 2)
        #expect(outcome.finished.count == 12)  // 125 ms at 10 ms each; the 13th is retried later
    }

    @Test func eitherSideTakesWhatTheOtherDoesNotUse() {
        let clock = FakeClock()
        let onlyNew = SizingPlan(
            due: ["/new"], walking: [], entries: ["/new": entry(sized: false, elapsed: 0)], budget: budget,
            deferredQuick: [])
        #expect(pass(onlyNew, clock: clock, work: ["/new": .seconds(1)]).unfinished.first?.spent == budget)

        let entries = ["/new": entry(sized: false, elapsed: 0), "/old": entry(sized: true, elapsed: 1)]
        let both = SizingPlan(due: ["/new", "/old"], walking: [], entries: entries, budget: budget, deferredQuick: [])
        // The measured folder finishes early, so the new one gets the rest.
        let outcome = pass(both, clock: clock, work: ["/new": .seconds(1), "/old": .milliseconds(25)])
        #expect(outcome.unfinished.first?.spent == budget - .milliseconds(25))
    }

    @Test func slowWalksOnOneSideLeaveSlotsForTheOther() {
        let clock = FakeClock()
        let slow = (0..<4).map { FakeWalk(path: "/slow\($0)", clock: clock, work: .seconds(60)) }
        var entries = ["/new": entry(sized: false, elapsed: 0)]
        for walk in slow { entries[walk.path] = entry(sized: true, elapsed: 60) }
        let plan = SizingPlan(
            due: ["/new"], walking: slow.map(\.path), entries: entries, budget: budget, deferredQuick: [])
        let outcome = pass(plan, active: slow, clock: clock, work: [:])
        #expect(outcome.finished.map(\.path) == ["/new"])
        #expect(outcome.unfinished.count == 4)
    }
}

/// The morning of 2026-12-25: about 880 small folders that kept changing, among them some that take seconds to walk,
/// and six new worktree build folders that filled the disk. Drives the tracker and pass scheduling as the app does, a
/// minute at a time, on a fake clock.
@Suite struct BusyNewFoldersRegressionTests {
    @Test func newBuildFoldersAreSizedSoonAndExplainTheDrop() throws {
        let start: TimeInterval = 1_000_000
        let appearance = 10  // minutes in
        let small = (0..<880).map { "/Users/x/Library/Application Support/app\($0)" }
        let slow = (0..<60).map { "/Users/x/Library/Caches/tool\($0)" }
        let targets = (0..<6).map { "/Users/x/code/app/.claude/worktrees/agent-\($0)/target" }
        let targetBytes: UInt64 = 8_000_000_000
        let clock = FakeClock()

        var tracker = BucketTracker()
        var sizes = small.map { BucketSize(time: start, path: $0, bytes: 10_000_000, status: .ok, elapsed: 0.011) }
        // Old enough to be due again from the first minute.
        sizes += slow.map { BucketSize(time: start - 3600, path: $0, bytes: 1_000_000_000, status: .ok, elapsed: 2) }
        tracker.restore(sizes)
        var disk: [DiskSample] = []
        var walks: [FakeWalk] = []
        var deferredQuick = Set<String>()
        var sizedAfter: [String: Int] = [:]  // minutes after appearing
        var remeasured = 0
        var slowRemeasured = 0

        for minute in 1...180 {
            let now = start + TimeInterval(minute) * 60
            var events = Dictionary(uniqueKeysWithValues: (small + slow).map { ($0, 3) })
            if minute >= appearance { for path in targets { events[path] = 1000 } }
            tracker.record(events: events)

            let entries = tracker.entries
            let plan = SizingPlan(
                due: tracker.due(now: now), walking: walks.map(\.path), entries: entries, budget: SizingPass.budget,
                deferredQuick: deferredQuick)
            let before = clock.now
            let outcome = SizingPass.run(
                plan: plan, active: walks, budget: SizingPass.budget, maximumWalks: 8, progress: SizingProgress(),
                now: { clock.now }
            ) { path in
                let slowWalk = targets.contains(path) || slow.contains(path)
                return FakeWalk(path: path, clock: clock, work: slowWalk ? .seconds(2) : .milliseconds(11))
            }
            #expect(clock.now - before <= SizingPass.budget)
            walks = outcome.unfinished
            if let path = outcome.deferredQuick { deferredQuick.insert(path) }

            for walk in outcome.finished {
                deferredQuick.remove(walk.path)
                let isTarget = targets.contains(walk.path)
                let isSlow = slow.contains(walk.path)
                let result = SizeResult(
                    path: walk.path, bytes: isTarget ? targetBytes : isSlow ? 1_000_000_000 : 10_000_000, files: 1,
                    directories: 1, status: .ok, unreadableDirectories: 0, elapsed: isTarget || isSlow ? 2 : 0.011,
                    created: isTarget ? start + TimeInterval(appearance) * 60 : start - 86_400)
                sizes.append(tracker.record(result, at: now))
                if isTarget {
                    if sizedAfter[walk.path] == nil { sizedAfter[walk.path] = minute - appearance }
                } else {
                    if isSlow { slowRemeasured += 1 }
                    remeasured += 1
                }
            }
            let written = minute >= appearance ? UInt64(min(minute - appearance, 60)) * targetBytes * 6 / 60 : 0
            let free = 80_000_000_000 - written
            disk.append(
                DiskSample(time: now, availableBytes: free, importantAvailableBytes: free, totalBytes: 500 << 30))
        }

        // Six walks of 2 seconds each in half of a quarter-second pass is 96 minutes of work.
        #expect(sizedAfter.count == 6)
        #expect(sizedAfter.values.allSatisfy { $0 <= 100 })
        #expect(sizedAfter.values.filter { $0 <= 70 }.count >= 4)
        // Folders measured before are still re-measured, small and slow.
        #expect(remeasured > 1000)
        #expect(slowRemeasured >= 3)

        let report = GrowthReport.compute(window: 3 * 3600, now: start + 180 * 60, sizes: sizes, disk: disk)
        #expect(report.meaningful.map(\.displayName) == ["app worktrees"])
        #expect(report.meaningful.first?.folders == 6)
        #expect(report.explainsMostOfDrop)
        #expect(
            report.summary(namingFolders: true) == [
                "Free space fell 48 GB in the last 3 hours.", "Most of it: app worktrees +48 GB.",
            ])
    }
}
