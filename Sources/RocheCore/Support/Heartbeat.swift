import Dispatch
import Foundation
import Synchronization

/// The last resort against a stall nobody foresaw: sampling and attribution beat after every tick, and a watcher on
/// its own thread relaunches Roche when one stops beating. Specific guards (skipped folders, the sizing watchdog,
/// subprocess timeouts) handle the known traps; this catches the rest.
///
/// Time is uptime, which stops while the Mac sleeps, so waking up never looks like a stall.
public final class Heartbeat: Sendable {
    public enum Component: String, Sendable, CaseIterable {
        /// Memory and disk ticks, every few seconds.
        case sampling
        /// Attribution passes, once a minute.
        case attribution

        /// How long without a beat counts as stalled. Generous: a tick normally takes milliseconds, and a stuck
        /// sizing walk is abandoned after 30 seconds without holding up the pass.
        public var limit: TimeInterval {
            switch self {
            case .sampling: 5 * 60
            case .attribution: 10 * 60
            }
        }
    }

    private let beats: Mutex<[Component: UInt64]>
    /// Uptime until which optional work (folder sizing) is paused because Roche has been using too much CPU.
    private let pausedUntil = Mutex<UInt64>(0)

    private let sizing = Mutex<TimeInterval>(0)

    /// CPU seconds spent sizing folders since launch, so the CPU guard can tell sizing from everything else.
    public var sizingCPU: TimeInterval { sizing.withLock { $0 } }

    /// Runs `work` and counts the calling thread's CPU time toward sizing.
    public func measuringSizing<T>(_ work: () -> T) -> T {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer {
            let used = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
            sizing.withLock { $0 += used }
        }
        return work()
    }

    public init(now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        beats = Mutex(Dictionary(uniqueKeysWithValues: Component.allCases.map { ($0, now) }))
    }

    public func pauseOptionalWork(for seconds: TimeInterval, now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        pausedUntil.withLock { $0 = now + UInt64(seconds * 1e9) }
    }

    public func optionalWorkPaused(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool {
        pausedUntil.withLock { now < $0 }
    }

    public func beat(_ component: Component, now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        beats.withLock { $0[component] = now }
    }

    /// The first component that hasn't beaten within its limit, with how long it has been silent.
    public func stalled(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> (Component, TimeInterval)? {
        beats.withLock { beats in
            for component in Component.allCases {
                guard let last = beats[component], now > last else { continue }
                let silent = Double(now - last) / 1e9
                if silent >= component.limit { return (component, silent) }
            }
            return nil
        }
    }
}

/// Whether a relaunch is allowed. At most one every six hours, so a stall that comes straight back after a relaunch
/// can't turn into a relaunch loop.
public struct RelaunchPolicy: Sendable {
    public static let minimumGap: TimeInterval = 6 * 3600

    public static func allowed(lastRelaunch: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastRelaunch else { return true }
        return now - lastRelaunch >= minimumGap || now < lastRelaunch
    }
}
