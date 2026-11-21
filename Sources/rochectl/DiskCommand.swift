import ArgumentParser
import Foundation
import RocheCore

struct Disk: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Summarize free space history, the forecast and which folders grew.")
    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions
    @Option(help: "The window for history and growth, for example 1h, 3h, 6h or 24h.")
    var window = "3h"
    @Option(help: "How many growing folders to list.")
    var top = 10

    struct Payload: Encodable {
        var window: TimeInterval
        var samples: Int
        var startAvailableBytes: UInt64?
        var endAvailableBytes: UInt64?
        var minAvailableBytes: UInt64?
        var latest: DiskSample?
        var forecast: DiskForecast?
        var growth: GrowthReport
        var snapshotCount: Int?
        var bucketsTracked: Int
    }

    func run() async throws {
        guard let seconds = DurationParser.seconds(window), seconds > 0 else {
            throw ValidationError("Can't read \(window). Use forms like 1h, 3h or 24h.")
        }
        guard let store = try database.openExisting() else { return }
        let now = Date().timeIntervalSince1970
        let disk = try await store.diskSamples(since: now - max(seconds, 3600))
        let inWindow = disk.filter { $0.time >= now - seconds }
        let sizes = try await store.bucketSizes(since: now - seconds)
        var growth = GrowthReport.compute(window: seconds, now: now, sizes: sizes, disk: disk)
        growth.buckets = Array(growth.buckets.prefix(top))
        let payload = Payload(
            window: seconds,
            samples: inWindow.count,
            startAvailableBytes: inWindow.first?.availableBytes,
            endAvailableBytes: inWindow.last?.availableBytes,
            minAvailableBytes: inWindow.map(\.availableBytes).min(),
            latest: inWindow.last,
            forecast: DiskForecaster().forecast(disk, now: now),
            growth: growth,
            snapshotCount: try await store.latestSnapshotCount()?.count,
            bucketsTracked: Set(try await store.latestBucketSizes().map(\.path)).count
        )
        if output.json { return try Output.json(payload) }

        guard let latest = payload.latest else {
            print("No disk samples in the last \(window).")
            return
        }
        print(
            "Free now \(Format.disk(latest.availableBytes)) of \(Format.disk(latest.totalBytes)) (\(Format.disk(latest.importantAvailableBytes)) including purgeable)."
        )
        if let start = payload.startAvailableBytes, let low = payload.minAvailableBytes {
            print(
                "Over the last \(window): started at \(Format.disk(start)), lowest \(Format.disk(low)), change \(Format.diskChange(Int64(latest.availableBytes) - Int64(start)))."
            )
        }
        if let forecast = payload.forecast { print("Forecast: \(Describe.forecast(forecast)).") }
        if let snapshots = payload.snapshotCount { print("Local snapshots: \(snapshots).") }

        print("\nFolders by growth over the last \(window) (\(payload.bucketsTracked) tracked):")
        if growth.buckets.isEmpty {
            print("  No folder was sized twice in this window yet.")
        } else {
            var rows = [["  Folder", "Change", "Size"]]
            for bucket in growth.buckets {
                rows.append([
                    "  " + BucketNaming.abbreviate(bucket.path)
                        + (bucket.status == .unreadable ? " (partly unreadable)" : ""),
                    Format.diskChange(bucket.change), Format.disk(bucket.endBytes),
                ])
            }
            print(Output.table(rows, rightAligned: [1, 2]))
        }
        if growth.freeDrop > 0 {
            print(
                "\nFree space fell \(Format.disk(Double(growth.freeDrop))); folder growth explains \(Format.disk(Double(growth.explained)))."
            )
        }
        if !growth.unreadable.isEmpty {
            print(
                "Some folders need Full Disk Access to size fully: \(growth.unreadable.map { BucketNaming.abbreviate($0) }.joined(separator: ", "))."
            )
        }
        print("Sizes are allocated space; APFS clones and hard links can make them overcount.")
    }
}
