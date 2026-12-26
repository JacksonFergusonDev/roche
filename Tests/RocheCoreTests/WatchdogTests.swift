import Dispatch
import Foundation
import Testing

@testable import RocheCore

@Suite struct WatchdogTests {
    @Test func returnsTheResultOfWorkThatFinishes() async {
        let result = await Watchdog.run(name: "test", interval: .milliseconds(20), isStuck: { false }) { 42 }
        #expect(result == 42)
    }

    @Test func abandonsWorkThatIsStuck() async {
        let release = DispatchSemaphore(value: 0)
        let result = await Watchdog.run(name: "test", interval: .milliseconds(20), isStuck: { true }) {
            // Stands in for an open() that never returns. If the watchdog doesn't give up first, the work finishes and
            // the result is 1, however busy the machine is.
            _ = release.wait(timeout: .now() + 30)
            return 1
        }
        #expect(result == nil)
        release.signal()
    }

    @Test func progressReportsTheDirectoryAWalkIsStuckIn() {
        let progress = SizingProgress()
        progress.enter("/slow", now: 1_000_000_000)
        #expect(progress.stuck(longerThan: 30, now: 20_000_000_000) == nil)
        #expect(progress.stuck(longerThan: 30, now: 31_000_000_000) == "/slow")
        progress.leave()
        #expect(progress.stuck(longerThan: 30, now: 99_000_000_000) == nil)
    }

    @Test func walksLeaveSkippedFoldersOut() throws {
        let directory = try TemporaryDirectory()
        let root = directory.url.appendingPathComponent("root").path
        try FileManager.default.createDirectory(atPath: root + "/trap", withIntermediateDirectories: true)
        try Data(repeating: 1, count: 50_000).write(to: URL(fileURLWithPath: root + "/trap/f"))
        var walk = SizingWalk(path: root)
        walk.skipping = [root + "/trap"]
        let finished = walk.run(until: nil)
        #expect(finished)
        #expect(walk.result.files == 0)
        #expect(walk.result.status == .ok)
    }

    @Test func quarantineCoversFoldersInsideAndExpiresAfterAWeek() {
        var quarantine = SizingQuarantine()
        quarantine.add("/a/trap", at: 0)
        #expect(quarantine.covers("/a/trap"))
        #expect(quarantine.covers("/a/trap/inner"))
        #expect(!quarantine.covers("/a/trapdoor"))
        #expect(!quarantine.covers("/a"))
        let earlyChange = quarantine.expire(now: SizingQuarantine.duration - 1)
        #expect(!earlyChange)
        let weekChange = quarantine.expire(now: SizingQuarantine.duration)
        #expect(weekChange)
        #expect(!quarantine.covers("/a/trap"))
    }

    @Test func heartbeatReportsAComponentSilentPastItsLimit() {
        let second: UInt64 = 1_000_000_000
        let heartbeat = Heartbeat(now: 0)
        heartbeat.beat(.attribution, now: 200 * second)
        #expect(heartbeat.stalled(now: 299 * second) == nil)
        let stalled = heartbeat.stalled(now: 300 * second)
        #expect(stalled?.0 == .sampling)
        heartbeat.beat(.sampling, now: 300 * second)
        heartbeat.beat(.sampling, now: 600 * second)
        #expect(heartbeat.stalled(now: 700 * second) == nil)
        #expect(heartbeat.stalled(now: 800 * second)?.0 == .attribution)
    }

    @Test func relaunchesAtMostEverySixHours() {
        #expect(RelaunchPolicy.allowed(lastRelaunch: nil, now: 100))
        #expect(!RelaunchPolicy.allowed(lastRelaunch: 100, now: 100 + RelaunchPolicy.minimumGap - 1))
        #expect(RelaunchPolicy.allowed(lastRelaunch: 100, now: 100 + RelaunchPolicy.minimumGap))
        // A clock set back doesn't block relaunches forever.
        #expect(RelaunchPolicy.allowed(lastRelaunch: 100, now: 50))
    }

    @Test func helpersThatHangAreStopped() throws {
        let clock = ContinuousClock()
        let start = clock.now
        #expect(throws: HelperTimeout.self) { try Watchlist.run("/bin/sleep", ["30"], timeout: 0.3) }
        #expect(clock.now - start < .seconds(5))
        #expect(try Watchlist.run("/bin/echo", ["hello"]) == "hello\n")
    }

    @Test func outputThatNeverArrivesIsAnErrorNotEmpty() {
        // The background sleep keeps the pipe open after the shell exits.
        #expect(throws: HelperTimeout.self) {
            try Watchlist.run("/bin/sh", ["-c", "sleep 3 & echo hello"], outputGrace: 0.2)
        }
    }
}
