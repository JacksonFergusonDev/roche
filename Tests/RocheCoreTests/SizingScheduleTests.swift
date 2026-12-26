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
            budget: budget, deferredQuick: ["/deferred"], now: 100_000)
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
            due: entries.keys.sorted(), walking: [], entries: entries, budget: budget, deferredQuick: [], now: 100_000)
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
            deferredQuick: [], now: 100_000)
        #expect(pass(onlyNew, clock: clock, work: ["/new": .seconds(1)]).unfinished.first?.spent == budget)

        let entries = ["/new": entry(sized: false, elapsed: 0), "/old": entry(sized: true, elapsed: 1)]
        let both = SizingPlan(
            due: ["/new", "/old"], walking: [], entries: entries, budget: budget, deferredQuick: [], now: 100_000)
        // The measured folder finishes early, so the new one gets the rest.
        let outcome = pass(both, clock: clock, work: ["/new": .seconds(1), "/old": .milliseconds(25)])
        #expect(outcome.unfinished.first?.spent == budget - .milliseconds(25))
    }

    @Test func aFolderStaysNewForThreeHoursAfterItWasCreated() {
        var young = entry(sized: true, elapsed: 2)
        young.created = 1000
        let plan = { (now: TimeInterval) in
            SizingPlan(
                due: ["/young"], walking: [], entries: ["/young": young], budget: self.budget, deferredQuick: [],
                now: now)
        }
        #expect(plan(1000 + 3 * 3600 - 1).new == ["/young"])
        #expect(plan(1000 + 3 * 3600).again == ["/young"])
    }

    @Test func theBusiestNewFolderGetsMostOfTheNewShare() {
        let clock = FakeClock()
        var entries = [
            "/busy": entry(sized: false, elapsed: 0), "/quiet": entry(sized: false, elapsed: 0),
            "/old": entry(sized: true, elapsed: 1),
        ]
        let work: [String: Duration] = ["/busy": .seconds(9), "/quiet": .seconds(9), "/old": .seconds(9)]
        func spent() -> [String: Duration] {
            let plan = SizingPlan(
                due: ["/quiet", "/busy", "/old"], walking: [], entries: entries, budget: budget, deferredQuick: [],
                now: 100_000)
            let outcome = pass(plan, clock: clock, work: work)
            return Dictionary(uniqueKeysWithValues: outcome.unfinished.map { ($0.path, $0.spent) })
        }
        entries["/busy"]?.eventsSinceSized = 999
        #expect(spent()["/old"] == budget / 2)
        #expect(spent()["/busy"] == budget / 2 * 3 / 4)
        // A very busy one widens the new share to three quarters.
        entries["/busy"]?.eventsSinceSized = 1000
        #expect(spent()["/old"] == budget / 4)
        #expect(spent()["/quiet"] == budget * 3 / 4 / 4)
    }

    @Test func aFolderTooBigForTheSmallestQuickSliceLosesNoWork() {
        let clock = FakeClock()
        // A very busy new folder leaves quick folders 31 ms, an eighth of the pass.
        var entries = [
            "/busy": entry(sized: false, elapsed: 0), "/medium": entry(sized: true, elapsed: 0.045),
            "/tiny": entry(sized: true, elapsed: 0.005), "/slow": entry(sized: true, elapsed: 5),
        ]
        entries["/busy"]?.eventsSinceSized = 5000
        let plan = SizingPlan(
            due: ["/busy", "/medium", "/tiny", "/slow"], walking: [], entries: entries, budget: budget,
            deferredQuick: [], now: 100_000)
        let outcome = pass(
            plan, clock: clock,
            work: [
                "/busy": .seconds(9), "/medium": .milliseconds(45), "/tiny": .milliseconds(5), "/slow": .seconds(5),
            ])
        // Nothing is started only to be thrown away, so nothing behind it has to wait.
        #expect(outcome.deferredQuick == nil)
        #expect(outcome.finished.map(\.path) == ["/tiny"])
        #expect(outcome.unfinished.contains { $0.path == "/medium" && $0.spent > .zero })
    }

    @Test func slowWalksOnOneSideLeaveSlotsForTheOther() {
        let clock = FakeClock()
        let slow = (0..<4).map { FakeWalk(path: "/slow\($0)", clock: clock, work: .seconds(60)) }
        var entries = ["/new": entry(sized: false, elapsed: 0)]
        for walk in slow { entries[walk.path] = entry(sized: true, elapsed: 60) }
        let plan = SizingPlan(
            due: ["/new"], walking: slow.map(\.path), entries: entries, budget: budget, deferredQuick: [], now: 100_000)
        let outcome = pass(plan, active: slow, clock: clock, work: [:])
        #expect(outcome.finished.map(\.path) == ["/new"])
        #expect(outcome.unfinished.count == 4)
    }
}

/// Drives the tracker and pass scheduling as the app does, a minute at a time, on a fake clock. Folders named in
/// `growing` are created at `appearance` and fill up over an hour, getting bigger and slower to walk as they do.
struct SizingSimulation {
    var tracker = BucketTracker()
    var walks: [FakeWalk] = []
    var deferredQuick = Set<String>()
    var sizes: [BucketSize] = []
    /// Seconds a walk of each folder takes once it's full.
    var cost: [String: Double] = [:]
    var events: [String: Int] = [:]
    var growing: [String] = []
    var appearance = 0
    let start: TimeInterval = 1_000_000
    let finalBytes: UInt64 = 8_000_000_000
    let clock = FakeClock()
    /// What each walk in progress will report: the size when it started.
    var walkBytes: [String: UInt64] = [:]
    var measured: [String: [Int]] = [:]
    var visible: [String: UInt64] = [:]

    func now(_ minute: Int) -> TimeInterval { start + TimeInterval(minute) * 60 }

    func filled(_ minute: Int) -> Double { min(1, max(0, Double(minute - appearance + 1) / 60)) }

    /// How much of what the growing folders hold now has been measured.
    func visibleShare(_ minute: Int) -> Double {
        let seen = growing.reduce(0.0) { $0 + Double(visible[$1] ?? 0) }
        return seen / (Double(finalBytes) * filled(minute) * Double(growing.count))
    }

    mutating func restore(_ paths: [String], cost seconds: Double, at time: TimeInterval) {
        let rows = paths.map { BucketSize(time: time, path: $0, bytes: 1_000_000, status: .ok, elapsed: seconds) }
        for path in paths { cost[path] = seconds }
        sizes += rows
        tracker.restore(rows)
    }

    mutating func run(minute: Int) {
        var batch = events
        // Build folders stop changing an hour after they're full.
        if minute >= appearance, minute < appearance + 120 {
            for (index, path) in growing.enumerated() { batch[path] = 700 + 300 * index }
        }
        tracker.record(events: batch)
        let plan = SizingPlan(
            due: tracker.due(now: now(minute)), walking: walks.map(\.path), entries: tracker.entries,
            budget: SizingPass.budget, deferredQuick: deferredQuick, now: now(minute))
        let before = clock.now
        var started: [String: UInt64] = [:]
        let outcome = SizingPass.run(
            plan: plan, active: walks, budget: SizingPass.budget, maximumWalks: 8, progress: SizingProgress(),
            now: { [clock] in clock.now }
        ) { path in
            let grows = growing.contains(path)
            started[path] = grows ? UInt64(Double(finalBytes) * filled(minute)) : 1_000_000
            let seconds = (cost[path] ?? 0.004) * (grows ? filled(minute) : 1)
            return FakeWalk(path: path, clock: clock, work: .seconds(seconds))
        }
        #expect(clock.now - before <= SizingPass.budget)
        walkBytes.merge(started) { $1 }
        walks = outcome.unfinished
        if let path = outcome.deferredQuick { deferredQuick.insert(path) }
        for walk in outcome.finished {
            deferredQuick.remove(walk.path)
            let bytes = walkBytes[walk.path] ?? 0
            let grows = growing.contains(walk.path)
            let result = SizeResult(
                path: walk.path, bytes: bytes, files: 1, directories: 1, status: .ok, unreadableDirectories: 0,
                elapsed: Double(walk.spent / .seconds(1)),
                created: grows ? now(appearance) : start - 86_400)
            sizes.append(tracker.record(result, at: now(minute)))
            measured[walk.path, default: []].append(minute)
            visible[walk.path] = bytes
        }
    }
}

@Suite struct BusyNewFoldersRegressionTests {
    /// The morning of 2026-12-25: about 880 small folders that kept changing, slow ones that take up to 20 seconds to
    /// walk, and six new worktree build folders that filled the disk over an hour.
    @Test func growingBuildFoldersStayInViewAndExplainTheDrop() throws {
        var simulation = SizingSimulation()
        simulation.appearance = 10
        simulation.growing = (0..<6).map { "/Users/x/code/app/.claude/worktrees/agent-\($0)/target" }
        // A build folder of a few tens of gigabytes takes about 3 seconds to walk.
        for path in simulation.growing { simulation.cost[path] = 3 }
        let small = (0..<880).map { "/Users/x/Library/Application Support/app\($0)" }
        // Walk times of the slow folders measured on a real Mac.
        let slowCosts = [
            19.7, 6.4, 14, 7, 10, 5.8, 3.4, 2.3, 14.3, 1.7, 3.4, 0.26, 7.1, 0.28, 0.19, 1.6, 0.14, 0.08, 0.08, 2.3,
        ]
        let slow = slowCosts.indices.map { "/Users/x/Library/Caches/tool\($0)" }
        simulation.restore(small, cost: 0.004, at: simulation.start - 600)
        for (path, seconds) in zip(slow, slowCosts) {
            simulation.restore([path], cost: seconds, at: simulation.start - 40_000)
        }
        for path in small + slow { simulation.events[path] = 1 }

        var disk: [DiskSample] = []
        var shares: [Int: Double] = [:]
        for minute in 0...180 {
            simulation.run(minute: minute)
            if minute >= 10, [30, 85].contains(minute - 10) { shares[minute - 10] = simulation.visibleShare(minute) }
            let written = minute >= 10 ? UInt64(simulation.filled(minute) * Double(simulation.finalBytes) * 6) : 0
            let free = 80_000_000_000 - written
            disk.append(
                DiskSample(
                    time: simulation.now(minute), availableBytes: free, importantAvailableBytes: free,
                    totalBytes: 500 << 30))
        }

        #expect(try #require(shares[30]) >= 0.3)
        #expect(try #require(shares[85]) >= 0.45)
        // Small folders are still re-measured, only less often.
        let smallMeasurements = small.reduce(0) { $0 + (simulation.measured[$1]?.count ?? 0) }
        #expect(smallMeasurements >= 1000)
        #expect(slow.contains { simulation.measured[$0] != nil })

        let report = GrowthReport.compute(
            window: 3 * 3600, now: simulation.now(180), sizes: simulation.sizes, disk: disk)
        #expect(report.meaningful.first?.displayName == "app worktrees")
        #expect(report.meaningful.first?.folders == 6)
        #expect(report.explainsMostOfDrop)
    }

    /// A first run: four huge watched folders that have never been measured would fill every slot for new folders.
    @Test func hugeUnmeasuredFoldersDoNotKeepABusyOneWaiting() {
        var simulation = SizingSimulation()
        simulation.appearance = 5
        simulation.growing = ["/Users/x/code/app/target"]
        simulation.cost[simulation.growing[0]] = 3
        let huge = (0..<4).map { "/Users/x/Library/huge\($0)" }
        for path in huge { simulation.cost[path] = 20 }
        simulation.tracker.setWatchlist(huge)
        simulation.tracker.priorityWatchlist = Set(huge)

        for minute in 0...480 { simulation.run(minute: minute) }

        let first = simulation.measured[simulation.growing[0]]?.first
        #expect(first.map { $0 - 5 <= 20 } == true)
        #expect(huge.allSatisfy { simulation.measured[$0] != nil })
    }
}
