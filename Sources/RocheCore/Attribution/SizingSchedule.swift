import Foundation

/// A directory walk that can be run in slices. `SizingWalk` is the real one; tests use fakes on a fake clock.
public protocol ResumableWalk: Sendable {
    var path: String { get }
    /// Walks until finished or until `deadline` passes. Returns true when finished.
    mutating func run(until deadline: ContinuousClock.Instant?, progress: SizingProgress?) -> Bool
}

extension SizingWalk: ResumableWalk {}

/// The due folders of one pass, split into new ones (`BucketTracker.Entry.isNew`) and known ones. Each list keeps the
/// order of `BucketTracker.due`.
public struct SizingPlan: Sendable, Equatable {
    /// Never measured, or still filling up.
    public var new: [String] = []
    /// Known, and small enough to finish within one slice.
    public var quick: [String] = []
    /// Known, but slow enough to walk across several passes.
    public var again: [String] = []
    /// Walks already in progress that belong to new folders.
    public var newWalks: Set<String> = []
    /// Events since each new folder was last measured, to find the busiest one.
    public var events: [String: Int] = [:]

    public init(
        due: [String], walking: [String], entries: [String: BucketTracker.Entry], budget: Duration,
        deferredQuick: Set<String>, now: TimeInterval
    ) {
        newWalks = Set(walking.filter { entries[$0]?.isNew(at: now) ?? true })
        for path in newWalks { events[path] = entries[path]?.eventsSinceSized }
        let walking = Set(walking)
        for path in due where !walking.contains(path) {
            guard let entry = entries[path], !entry.isNew(at: now) else {
                new.append(path)
                events[path] = entries[path]?.eventsSinceSized
                continue
            }
            // Quick folders can get as little as an eighth of the budget, so only those that fit that are quick: a
            // quick walk that runs out of time is thrown away.
            if !deferredQuick.contains(path), Duration.seconds(entry.lastElapsed) < budget / 8 {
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

    /// A new folder with this many events since it was last measured is filling up fast.
    static let veryBusy = 1000

    public struct Outcome<Walk: ResumableWalk>: Sendable {
        public var finished: [Walk]
        /// Walks that used their slice without finishing, to continue next pass.
        public var unfinished: [Walk]
        /// A quick folder that needs to be retried in the resumable queue.
        public var deferredQuick: String?
    }

    /// New folders get half of each pass, or three quarters while a very busy one is waiting, and known folders the
    /// rest; either side takes what the other doesn't use. Among new folders the busiest gets three quarters of the
    /// time. Within the known share, quick folders and resumable walks split the time evenly. Each side has its own
    /// walk slots, so slow walks on one can't shut out the other.
    public static func run<Walk: ResumableWalk>(
        plan: SizingPlan, active: [Walk], budget: Duration, maximumWalks: Int, progress: SizingProgress,
        now: () -> ContinuousClock.Instant = { ContinuousClock().now }, makeWalk: (String) -> Walk
    ) -> Outcome<Walk> {
        let deadline = now() + budget
        // Few new folders walk at once, so each finishes while its size is still current.
        let slots = max(1, maximumWalks / 2)
        let newSlots = max(1, maximumWalks / 4)
        var finished: [Walk] = []
        var new = Lane(
            queue: plan.new[...], active: active.filter { plan.newWalks.contains($0.path) }, events: plan.events)
        var again = Lane(queue: plan.again[...], active: active.filter { !plan.newWalks.contains($0.path) })

        let knownWork = !plan.quick.isEmpty || !again.isEmpty
        let share = plan.events.values.contains { $0 >= veryBusy } ? budget * 3 / 4 : budget / 2
        new.run(
            until: knownWork ? now() + share : deadline, slots: newSlots, finished: &finished, progress: progress,
            now: now, makeWalk: makeWalk)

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
        new.run(until: deadline, slots: newSlots, finished: &finished, progress: progress, now: now, makeWalk: makeWalk)
        return Outcome(finished: finished, unfinished: new.active + again.active, deferredQuick: deferredQuick)
    }

    /// A queue of folders and the walks in progress from it, which share time round-robin. With `events`, the busiest
    /// folder, walking or waiting, first gets three quarters of the time to itself. It may take one slot more than
    /// the rest, so slow walks in every slot don't keep it waiting.
    private struct Lane<Walk: ResumableWalk> {
        var queue: ArraySlice<String>
        var active: [Walk]
        var events: [String: Int] = [:]

        var isEmpty: Bool { queue.isEmpty && active.isEmpty }

        mutating func run(
            until deadline: ContinuousClock.Instant, slots: Int, finished: inout [Walk], progress: SizingProgress,
            now: () -> ContinuousClock.Instant, makeWalk: (String) -> Walk
        ) {
            var focus: String?
            let focusDeadline = now() + (deadline - now()) * 3 / 4
            while now() < focusDeadline, let index = busiest(slots: slots, makeWalk: makeWalk) {
                focus = active[index].path
                guard active[index].run(until: focusDeadline, progress: progress) else { break }
                finished.append(active.remove(at: index))
                focus = nil
            }
            share(
                until: deadline, except: focus, slots: slots, finished: &finished, progress: progress, now: now,
                makeWalk: makeWalk)
            // Whatever the others didn't use goes back to the busiest.
            if focus != nil {
                share(
                    until: deadline, except: nil, slots: slots, finished: &finished, progress: progress, now: now,
                    makeWalk: makeWalk)
            }
        }

        /// The index of the walk for the folder with the most events, starting it if it's still waiting.
        private mutating func busiest(slots: Int, makeWalk: (String) -> Walk) -> Int? {
            func count(_ path: String) -> Int { events[path] ?? 0 }
            let walking = active.indices.max { count(active[$0].path) < count(active[$1].path) }
            if active.count <= slots, let waiting = queue.indices.max(by: { count(queue[$0]) < count(queue[$1]) }),
                count(queue[waiting]) > walking.map({ count(active[$0].path) }) ?? 0
            {
                active.append(makeWalk(queue.remove(at: waiting)))
                return active.count - 1
            }
            return walking.flatMap { count(active[$0].path) > 0 ? $0 : nil }
        }

        /// Round-robin over the walks other than `except`, filling free slots from the queue.
        private mutating func share(
            until deadline: ContinuousClock.Instant, except: String?, slots: Int, finished: inout [Walk],
            progress: SizingProgress, now: () -> ContinuousClock.Instant, makeWalk: (String) -> Walk
        ) {
            while now() < deadline {
                while active.count < slots, let path = queue.popFirst() { active.append(makeWalk(path)) }
                let turns = active.count { $0.path != except }
                guard turns > 0 else { return }
                var unfinished: [Walk] = []
                var turn = 0
                var completed = false
                for var walk in active {
                    if walk.path != except {
                        let left = deadline - now()
                        let slice = left / (turns - turn)
                        turn += 1
                        if left > .zero, walk.run(until: now() + slice, progress: progress) {
                            finished.append(walk)
                            completed = true
                            continue
                        }
                    }
                    unfinished.append(walk)
                }
                active = unfinished
                // Every walk used its whole slice, so the time is gone.
                if !completed { return }
            }
        }
    }
}
