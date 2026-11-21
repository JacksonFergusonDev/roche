import Foundation
import Testing

@testable import RocheCore

@Suite struct AppGroupingTests {
    @Test func helpersInsideAppBundleCountTowardTheOutermostApp() {
        let path =
            "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/A/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        let group = AppGrouping.group(forPath: path)
        #expect(group.name == "Google Chrome")
        #expect(group.bundlePath == "/Applications/Google Chrome.app")
        #expect(group.key == "/Applications/Google Chrome.app")
    }

    @Test func processesOutsideBundlesGroupByExecutableName() {
        let group = AppGrouping.group(forPath: "/opt/homebrew/bin/node")
        #expect(group.name == "node")
        #expect(group.bundlePath == nil)
    }

    @Test func aDirectoryNamedDotAppAloneIsNotABundle() {
        #expect(AppGrouping.group(forPath: "/tmp/.app/tool").name == "tool")
    }

    @Test func topGroupsSumsFootprintsAndKeepsTheLargestPID() {
        let processes = [
            ProcessRecord(pid: 1, path: "/Applications/Slack.app/Contents/MacOS/Slack", footprintBytes: 100),
            ProcessRecord(
                pid: 2,
                path: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper",
                footprintBytes: 300),
            ProcessRecord(pid: 3, path: "/usr/bin/python3", footprintBytes: 250),
            ProcessRecord(pid: 4, path: "/usr/local/bin/python3", footprintBytes: 10),
            ProcessRecord(pid: 5, path: "/usr/bin/tiny", footprintBytes: 1),
        ]
        let groups = AppGrouping.topGroups(processes, limit: 2)
        #expect(groups.map(\.name) == ["Slack", "python3"])
        #expect(groups[0].footprintBytes == 400)
        #expect(groups[0].processCount == 2)
        #expect(groups[0].largestPID == 2)
        #expect(groups[1].footprintBytes == 260)
    }
}

@Suite struct MemorySampleTests {
    func reading(time: TimeInterval, swapIn: UInt64, swapOut: UInt64) -> MemoryReading {
        MemoryReading(
            time: time, pressure: .warning,
            counters: VMCounters(
                swapInBytes: swapIn, swapOutBytes: swapOut, compressionBytes: 0, decompressionBytes: 0,
                pageInBytes: 0),
            compressorBytes: 1, swapUsedBytes: 2, swapTotalBytes: 3, physicalBytes: 4)
    }

    @Test func ratesAreDeltasPerSecond() throws {
        let sample = try #require(
            MemorySample(
                from: reading(time: 0, swapIn: 0, swapOut: 100), to: reading(time: 5, swapIn: 500, swapOut: 600)))
        #expect(sample.swapInRate == 100)
        #expect(sample.swapOutRate == 100)
        #expect(sample.swapRate == 200)
        #expect(sample.pressure == .warning)
    }

    @Test func countersThatGoBackwardsCountAsZero() throws {
        let sample = try #require(
            MemorySample(from: reading(time: 0, swapIn: 900, swapOut: 0), to: reading(time: 1, swapIn: 5, swapOut: 0)))
        #expect(sample.swapInRate == 0)
    }

    @Test func readingsOutOfOrderGiveNoSample() {
        #expect(
            MemorySample(from: reading(time: 5, swapIn: 0, swapOut: 0), to: reading(time: 5, swapIn: 0, swapOut: 0))
                == nil)
    }

    @Test func pressureLevelFromRawSysctlValue() {
        #expect(PressureLevel(rawLevel: 0) == .normal)
        #expect(PressureLevel(rawLevel: 1) == .normal)
        #expect(PressureLevel(rawLevel: 2) == .warning)
        #expect(PressureLevel(rawLevel: 4) == .critical)
        #expect(PressureLevel.warning < .critical)
    }
}

@Suite struct LiveSamplerTests {
    @Test func memorySamplerReadsPlausibleValues() throws {
        let reading = try DarwinMemorySampler().read()
        #expect(reading.physicalBytes > 1 << 30)
        #expect(reading.swapTotalBytes >= reading.swapUsedBytes)
    }

    @Test func processSamplerFindsThisProcess() {
        let (processes, _) = DarwinProcessSampler().read()
        let me = processes.first { $0.pid == getpid() }
        #expect(me != nil)
        #expect((me?.footprintBytes ?? 0) > 0)
    }

    @Test func diskSamplerReadsTheHomeVolume() throws {
        let sample = try VolumeDiskSampler().read()
        #expect(sample.totalBytes > 0)
        #expect(sample.availableBytes <= sample.totalBytes)
    }

}

@Suite struct ScheduleTests {
    let schedule = SamplingSchedule()

    @Test func appSamplingSpeedsUpUnderPressure() {
        #expect(schedule.appsDue(now: 100, last: nil, pressure: .normal))
        #expect(!schedule.appsDue(now: 100, last: 80, pressure: .normal))
        #expect(schedule.appsDue(now: 100, last: 80, pressure: .warning))
        #expect(schedule.appsDue(now: 140, last: 80, pressure: .normal))
    }

    @Test func diskEveryMinute() {
        #expect(schedule.diskDue(now: 0, last: nil))
        #expect(!schedule.diskDue(now: 30, last: 0))
        #expect(schedule.diskDue(now: 60, last: 0))
    }
}
