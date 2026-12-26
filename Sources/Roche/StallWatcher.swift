import AppKit
import Darwin
import RocheCore
import Synchronization
import os

/// Watches the heartbeat from its own dispatch queue, away from the actors it checks, and relaunches Roche when
/// sampling or attribution stops beating. See `Heartbeat`.
final class StallWatcher: Sendable {
    static let shared = StallWatcher()
    private static let lastRelaunchKey = "lastStallRelaunch"
    private let queue = DispatchQueue(label: "me.jacksonferguson.roche.stall-watcher", qos: .utility)
    private let timer: DispatchSourceTimer
    private let log = Logger(subsystem: Roche.logSubsystem, category: "watchdog")
    private let budget = Mutex(SelfBudget())

    private init() {
        timer = DispatchSource.makeTimerSource(queue: queue)
    }

    func watch(_ heartbeat: Heartbeat) {
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
        timer.setEventHandler { [self] in check(heartbeat) }
        timer.resume()
    }

    private func check(_ heartbeat: Heartbeat) {
        if let (component, silent) = heartbeat.stalled() {
            relaunchIfAllowed(because: "\(component.rawValue) silent for \(Int(silent))s")
            return
        }
        checkOwnCost(heartbeat)
    }

    /// Roche must never be the cause of the problem it reports: too much CPU spent sizing folders pauses sizing for an
    /// hour, other high CPU use is logged, and a footprint far past what Roche needs (most likely a leak) relaunches it.
    private func checkOwnCost(_ heartbeat: Heartbeat) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu =
            Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        let footprint = status == 0 ? info.ri_phys_footprint : 0
        let uptime = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        let (decision, pause) = budget.withLock {
            (
                $0.record(uptime: uptime, cpu: cpu, sizing: heartbeat.sizingCPU, footprint: footprint),
                $0.pauseDuration
            )
        }
        switch decision {
        case .ok:
            break
        case .shedLoad(let average, let sizing):
            log.fault(
                "Roche averaged \(average * 100, format: .fixed(precision: 2))% CPU, \(sizing * 100, format: .fixed(precision: 2))% sizing folders; pausing folder sizing for an hour"
            )
            heartbeat.pauseOptionalWork(for: pause)
        case .overBudget(let average, let sizing):
            log.error(
                "Roche averaged \(average * 100, format: .fixed(precision: 2))% CPU, \(sizing * 100, format: .fixed(precision: 2))% sizing folders; not pausing sizing"
            )
        case .relaunch(let footprint):
            relaunchIfAllowed(because: "memory footprint \(footprint / 1_048_576) MB")
        }
    }

    private func relaunchIfAllowed(because reason: String) {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let last = defaults.object(forKey: Self.lastRelaunchKey) as? TimeInterval
        guard RelaunchPolicy.allowed(lastRelaunch: last, now: now) else {
            log.fault("\(reason, privacy: .public); relaunched recently, so waiting")
            return
        }
        log.fault("\(reason, privacy: .public); relaunching Roche")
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
