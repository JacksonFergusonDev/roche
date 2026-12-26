import Dispatch
import Foundation
import Synchronization

/// Which directory a sizing walk is in and since when, readable from another thread. The clock is uptime, which
/// stops while the Mac sleeps, so sleep never looks like a stuck walk.
public final class SizingProgress: Sendable {
    private struct Position {
        var path: String?
        var since: UInt64 = 0
    }

    private let position = Mutex(Position())

    public init() {}

    func enter(_ path: String, now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        position.withLock { $0 = Position(path: path, since: now) }
    }

    func leave() {
        position.withLock { $0 = Position() }
    }

    /// The directory the walk has been in for at least `limit` seconds of awake time, if any.
    public func stuck(longerThan limit: TimeInterval, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> String? {
        position.withLock { position in
            guard let path = position.path, now >= position.since else { return nil }
            return Double(now - position.since) / 1e9 >= limit ? path : nil
        }
    }
}

/// Runs blocking work that touches the outside world (other people's folders, file providers) on a thread of its own,
/// and gives up on it when it stops making progress.
///
/// A thread stuck in the kernel can't be cancelled or killed, so giving up means abandoning it: the caller carries on
/// and the thread's result, if it ever arrives, is dropped. Callers bound how many threads they abandon.
public enum Watchdog {
    /// Returns `work`'s result, or nil if `isStuck` returned true first. `isStuck` is checked every `interval`.
    public static func run<T: Sendable>(
        name: String, interval: Duration = .seconds(5), isStuck: @escaping @Sendable () -> Bool,
        work: @escaping @Sendable () -> T
    ) async -> T? {
        let outcome = Outcome<T>()
        return await withCheckedContinuation { continuation in
            outcome.start(continuation)
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            let nanoseconds =
                interval.components.seconds * 1_000_000_000 + interval.components.attoseconds / 1_000_000_000
            timer.schedule(deadline: .now() + .nanoseconds(Int(nanoseconds)), repeating: .nanoseconds(Int(nanoseconds)))
            timer.setEventHandler {
                if isStuck() { outcome.finish(nil) }
            }
            outcome.onFinish { timer.cancel() }
            timer.resume()
            let thread = Thread {
                outcome.finish(work())
            }
            thread.name = name
            thread.qualityOfService = .utility
            thread.start()
        }
    }

    /// Resumes the continuation exactly once, with whichever of the work and the watchdog finishes first.
    private final class Outcome<T: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<T?, Never>?
            var cleanup: (@Sendable () -> Void)?
            var finished = false
        }

        private let state = Mutex(State())

        func start(_ continuation: CheckedContinuation<T?, Never>) {
            state.withLock { $0.continuation = continuation }
        }

        func onFinish(_ cleanup: @escaping @Sendable () -> Void) {
            let runNow = state.withLock { state -> Bool in
                if state.finished { return true }
                state.cleanup = cleanup
                return false
            }
            if runNow { cleanup() }
        }

        func finish(_ value: T?) {
            let (continuation, cleanup) = state.withLock {
                state -> (CheckedContinuation<T?, Never>?, (@Sendable () -> Void)?) in
                guard !state.finished else { return (nil, nil) }
                state.finished = true
                defer { state.continuation = nil; state.cleanup = nil }
                return (state.continuation, state.cleanup)
            }
            cleanup?()
            continuation?.resume(returning: value)
        }
    }
}

/// Directories a sizing walk got stuck in. They're skipped for a week, then tried again in case the cause (a hung
/// file provider, a disk that went away) has cleared.
public struct SizingQuarantine: Codable, Sendable, Equatable {
    public static let duration: TimeInterval = 7 * 86_400
    /// Path and when it was quarantined.
    public private(set) var entries: [String: TimeInterval] = [:]

    public init() {}

    public mutating func add(_ path: String, at time: TimeInterval) {
        entries[path] = time
    }

    /// Drops entries older than a week. Returns whether anything changed.
    @discardableResult
    public mutating func expire(now: TimeInterval) -> Bool {
        let before = entries.count
        entries = entries.filter { now - $0.value < Self.duration }
        return entries.count != before
    }

    public var paths: Set<String> { Set(entries.keys) }

    /// Whether `path` is a quarantined directory or inside one, so a walk of it would only find the same trap.
    public func covers(_ path: String) -> Bool {
        entries.keys.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
