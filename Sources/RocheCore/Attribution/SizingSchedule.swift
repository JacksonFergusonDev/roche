import Foundation

/// A directory walk that can be run in slices. `SizingWalk` is the real one; tests use fakes on a fake clock.
public protocol ResumableWalk: Sendable {
    var path: String { get }
    /// Walks until finished or until `deadline` passes. Returns true when finished.
    mutating func run(until deadline: ContinuousClock.Instant?, progress: SizingProgress?) -> Bool
}

extension SizingWalk: ResumableWalk {}

/// The due folders of one pass, split by whether Roche has measured them before. Each list keeps the order of
/// `BucketTracker.due`.
public struct SizingPlan: Sendable, Equatable {
    /// Never measured.
    public var new: [String] = []
    /// Measured before, and small enough to finish within one slice.
    public var quick: [String] = []
    /// Measured before, but slow enough to walk across several passes.
    public var again: [String] = []
    /// Walks already in progress that belong to folders never measured.
    public var newWalks: Set<String> = []

    public init(
        due: [String], walking: [String], entries: [String: BucketTracker.Entry], budget: Duration,
        deferredQuick: Set<String>
    ) {
        newWalks = Set(walking.filter { entries[$0]?.lastSized == nil })
        let walking = Set(walking)
        for path in due where !walking.contains(path) {
            guard let entry = entries[path], entry.lastSized != nil else {
                new.append(path)
                continue
            }
            // A quarter of the budget is the smallest slice quick folders get, so only those that fit in it are quick.
            if !deferredQuick.contains(path), Duration.seconds(entry.lastElapsed) < budget / 4 {
                quick.append(path)
            } else {
                again.append(path)
            }
        }
    }
}

/// One pass of sizing work, run off the actor so a blocking system call can't hold it.
public enum SizingPass {
    /// The sizing work allowed in each one-minute pass. See engineering/decisions/attribution-cost.md.
    public static let budget: Duration = .milliseconds(250)

    public struct Outcome<Walk: ResumableWalk>: Sendable {
        public var finished: [Walk]
        /// Walks that used their slice without finishing, to continue next pass.
        public var unfinished: [Walk]
        /// A quick folder that needs to be retried in the resumable queue.
        public var deferredQuick: String?
    }

    /// Half of each pass is kept for folders never measured and half for measuring others again, and either side
    /// takes what the other doesn't use. Within the second half, quick folders and resumable walks split the time the
    /// same way. Each side keeps its own half of the walk slots, so slow walks on one can't shut out the other.
    public static func run<Walk: ResumableWalk>(
        plan: SizingPlan, active: [Walk], budget: Duration, maximumWalks: Int, progress: SizingProgress,
        now: () -> ContinuousClock.Instant = { ContinuousClock().now }, makeWalk: (String) -> Walk
    ) -> Outcome<Walk> {
        let deadline = now() + budget
        let slots = max(1, maximumWalks / 2)
        var finished: [Walk] = []
        var new = Lane(queue: plan.new[...], active: active.filter { plan.newWalks.contains($0.path) })
        var again = Lane(queue: plan.again[...], active: active.filter { !plan.newWalks.contains($0.path) })

        let knownWork = !plan.quick.isEmpty || !again.isEmpty
        new.run(
            until: knownWork ? now() + budget / 2 : deadline, slots: slots, finished: &finished,
            progress: progress, now: now, makeWalk: makeWalk)

        let quickDeadline = again.isEmpty ? deadline : now() + (deadline - now()) / 2
        var deferredQuick: String?
        for path in plan.quick {
            guard now() < quickDeadline else { break }
            var walk = makeWalk(path)
            if walk.run(until: quickDeadline, progress: progress) {
                finished.append(walk)
            } else {
                deferredQuick = path
                break
            }
        }
        again.run(
            until: deadline, slots: slots, finished: &finished, progress: progress, now: now, makeWalk: makeWalk)
        new.run(until: deadline, slots: slots, finished: &finished, progress: progress, now: now, makeWalk: makeWalk)
        return Outcome(finished: finished, unfinished: new.active + again.active, deferredQuick: deferredQuick)
    }

    /// A queue of folders and the walks in progress from it, which share time round-robin.
    private struct Lane<Walk: ResumableWalk> {
        var queue: ArraySlice<String>
        var active: [Walk]

        var isEmpty: Bool { queue.isEmpty && active.isEmpty }

        mutating func run(
            until deadline: ContinuousClock.Instant, slots: Int, finished: inout [Walk], progress: SizingProgress,
            now: () -> ContinuousClock.Instant, makeWalk: (String) -> Walk
        ) {
            while now() < deadline {
                while active.count < slots, let path = queue.popFirst() { active.append(makeWalk(path)) }
                guard !active.isEmpty else { return }
                var unfinished: [Walk] = []
                for (index, var walk) in active.enumerated() {
                    let left = deadline - now()
                    if left > .zero, walk.run(until: now() + left / (active.count - index), progress: progress) {
                        finished.append(walk)
                    } else {
                        unfinished.append(walk)
                    }
                }
                let stalled = unfinished.count == active.count
                active = unfinished
                // Every walk used its whole slice, so the time is gone.
                if stalled { return }
            }
        }
    }
}
