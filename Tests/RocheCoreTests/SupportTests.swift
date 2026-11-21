import Foundation
import Testing

@testable import RocheCore

@Test func bundleIdentifierMatchesLogSubsystem() {
    #expect(Roche.logSubsystem == Roche.bundleIdentifier)
}

@Suite struct FormatTests {
    @Test(arguments: [
        (UInt64(0), "0 bytes") as (UInt64, String), (UInt64(512 * 1024 * 1024), "512 MB"),
        (UInt64(9.1 * 1_073_741_824), "9.1 GB"),
        (UInt64(1_932_735_283), "1.8 GB"), (UInt64(12 * 1_073_741_824), "12 GB"),
    ])
    func memoryUsesBinaryUnits(bytes: UInt64, text: String) {
        #expect(Format.memory(bytes) == text)
    }

    @Test func diskUsesDecimalUnits() {
        #expect(Format.disk(UInt64(18_000_000_000)) == "18 GB")
        #expect(Format.disk(UInt64(6_200_000_000)) == "6.2 GB")
        #expect(Format.diskChange(14_000_000_000) == "+14 GB")
        #expect(Format.diskChange(-2_100_000_000) == "-2.1 GB")
    }

    @Test func changesAndRates() {
        #expect(Format.memoryChange(Int64(3.4 * 1_073_741_824)) == "+3.4 GB")
        #expect(Format.rate(21 * 1024 * 1024) == "21 MB/s")
    }

    static let durationCases: [(Double, String)] = [
        (30, "less than a minute"), (60, "about 1 minute"), (40 * 60, "about 40 minutes"),
        (90 * 60, "about 1.5 hours"), (3600, "about 1 hour"), (20 * 3600, "about 20 hours"),
        (72 * 3600, "about 3 days"),
    ]

    @Test(arguments: durationCases)
    func durations(seconds: Double, text: String) {
        #expect(Format.duration(seconds) == text)
    }

    @Test func windows() {
        #expect(Format.window(3600) == "hour")
        #expect(Format.window(3 * 3600) == "3 hours")
        #expect(Format.window(15 * 60) == "15 minutes")
    }

    @Test func durationParser() {
        #expect(DurationParser.seconds("10m") == 600)
        #expect(DurationParser.seconds("3h") == 10_800)
        #expect(DurationParser.seconds("45s") == 45)
        #expect(DurationParser.seconds("2d") == 172_800)
        #expect(DurationParser.seconds("90") == 90)
        #expect(DurationParser.seconds("x") == nil)
    }
}

@Suite struct FixtureCodecTests {
    @Test func recordsRoundTripAsJSONLines() throws {
        let records: [FixtureRecord] = [
            .memory(MemorySample(time: 1, pressure: .critical, swapInRate: 5, swapOutRate: 6)),
            .apps(
                AppSample(
                    time: 2,
                    groups: [
                        AppGroup(
                            key: "/Applications/X.app", name: "X", bundlePath: "/Applications/X.app",
                            footprintBytes: 9, processCount: 2, largestPID: 7)
                    ])),
            .disk(DiskSample(time: 3, availableBytes: 1, importantAvailableBytes: 2, totalBytes: 3)),
        ]
        var data = Data("# comment line\n".utf8)
        for record in records.reversed() { data.append(try FixtureCodec.encodeLine(record)) }
        let decoded = try FixtureCodec.decode(data)
        #expect(decoded == records)
        let line = String(decoding: try FixtureCodec.encodeLine(records[0]), as: UTF8.self)
        #expect(line.contains("\"kind\":\"memory\""))
        #expect(!line.contains("\n\n"))
    }

    @Test func badLinesReportTheirNumber() {
        #expect(throws: SamplingError.self) { try FixtureCodec.decode(Data("{\"kind\":\"memory\"}\n".utf8)) }
    }
}

@Suite struct AppGrowthTests {
    func sample(_ time: TimeInterval, _ bytes: UInt64) -> AppSample {
        AppSample(
            time: time,
            groups: [
                AppGroup(key: "k", name: "K", bundlePath: nil, footprintBytes: bytes, processCount: 1, largestPID: 1)
            ])
    }

    @Test func comparesAgainstClosestSamplesAt15And60Minutes() {
        let now: TimeInterval = 10_000
        let history = [sample(now - 3600 - 30, 100), sample(now - 900 + 20, 400), sample(now - 600, 450)]
        let growth = AppGrowth.compute(current: sample(now, 1000), history: history)
        #expect(growth["k"] == AppGrowth(change15m: 600, change60m: 900))
    }

    @Test func growthIsUnknownWithoutHistoryNearTheTarget() {
        let growth = AppGrowth.compute(current: sample(10_000, 1000), history: [sample(10_000 - 2000, 1)])
        #expect(growth["k"] == AppGrowth(change15m: nil, change60m: nil))
    }
}
