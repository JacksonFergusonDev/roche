import AppKit
import RocheCore
import os

/// Watches the heartbeat from its own dispatch queue, away from the actors it checks, and relaunches Roche when
/// sampling or attribution stops beating. See `Heartbeat`.
final class StallWatcher: Sendable {
    static let shared = StallWatcher()
    private static let lastRelaunchKey = "lastStallRelaunch"
    private let queue = DispatchQueue(label: "me.jacksonferguson.roche.stall-watcher", qos: .utility)
    private let timer: DispatchSourceTimer
    private let log = Logger(subsystem: Roche.logSubsystem, category: "watchdog")

    private init() {
        timer = DispatchSource.makeTimerSource(queue: queue)
    }

    func watch(_ heartbeat: Heartbeat) {
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
        timer.setEventHandler { [self] in check(heartbeat) }
        timer.resume()
    }

    private func check(_ heartbeat: Heartbeat) {
        guard let (component, silent) = heartbeat.stalled() else { return }
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let last = defaults.object(forKey: Self.lastRelaunchKey) as? TimeInterval
        guard RelaunchPolicy.allowed(lastRelaunch: last, now: now) else {
            log.fault(
                "\(component.rawValue, privacy: .public) silent for \(Int(silent))s; relaunched recently, so waiting")
            return
        }
        log.fault("\(component.rawValue, privacy: .public) silent for \(Int(silent))s; relaunching Roche")
        defaults.set(now, forKey: Self.lastRelaunchKey)
        relaunch()
    }

    /// Starts a new copy once this one has gone, then exits without waiting on the stuck work. `-n` because the old
    /// process can linger while a thread blocked in the kernel is torn down, and plain `open` would just activate it.
    private func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 2; /usr/bin/open -n \"$0\"", Bundle.main.bundlePath]
        do {
            try process.run()
            exit(0)
        } catch {
            log.fault("relaunch failed: \(error)")
        }
    }
}
