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
        var caches: [CacheUsage]
        var snapshotCount: Int?
        var bucketsTracked: Int
    }

    func run() async throws {
        guard let seconds = DurationParser.seconds(window), seconds > 0 else {
            throw ValidationError("Can't read \(window). Use forms like 1h, 3h or 24h.")
        }
        guard top >= 0 else { throw ValidationError("--top must be zero or greater.") }
        guard let store = try await database.openForReading() else { return }
        let now = Date().timeIntervalSince1970
        let disk = try await store.diskSamples(since: now - max(seconds, 3600))
        let inWindow = disk.filter { $0.time >= now - seconds }
        let since = now - max(seconds, CacheUsage.maximumSampleAge)
        let sizes = try await store.latestBucketSizes(before: since) + store.bucketSizes(since: since)
        let catalog = CacheCatalog(access: FolderAccess.current(), brewCache: Watchlist.resolveBrewCache())
        let caches = CacheUsage.report(sizes: sizes, window: seconds, now: now, catalog: catalog)
        var growth = GrowthReport.compute(window: seconds, now: now, sizes: sizes, disk: disk)
        let health =
            AppHealthState.decode(try await store.state(AppHealthState.stateKey))
            ?? AppHealthState()
        growth.unmeasured = health.isBehind(
            lastMeasurement: sizes.map(\.time).max(),
            recentEvents: try await store.eventCount(since: now - BucketTracker.behindAfter), now: now)
        // Worded from the whole report and naming its folders, so `--top` doesn't change what it says.
        let summary = growth.freeDrop > 0 || growth.unmeasured == true ? growth.summary(namingFolders: true) : []
        let listed = Array(growth.meaningful.prefix(top))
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
            caches: caches,
            snapshotCount: try await store.latestSnapshotCount()?.count,
            bucketsTracked: Set(try await store.latestBucketSizes().map(\.path)).count
        )
        if output.json { return try Output.json(payload) }

        if let latest = payload.latest {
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

        } else {
            print("No disk samples in the last \(window).")
        }

        print("\nFolders by growth over the last \(window) (\(payload.bucketsTracked) tracked):")
        if growth.meaningful.isEmpty {
            print("  No folder grew enough to list.")
        } else if !listed.isEmpty {
            var rows = [["  Folder", "Change", "Size"]]
            for bucket in listed {
                rows.append([
                    "  " + BucketNaming.abbreviate(bucket.path)
                        + (bucket.name.map {
                            " (\($0), \(bucket.folders ?? 1) folder\(bucket.folders == 1 ? "" : "s"))"
                        } ?? "")
                        + (bucket.status == .unreadable ? " (partly unreadable)" : ""),
                    Format.diskChange(bucket.change), Format.disk(bucket.endBytes),
                ])
            }
            print(Output.table(rows, rightAligned: [1, 2]))
        }
        if !summary.isEmpty {
            print("\n" + summary.joined(separator: " "))
        }
        if !growth.unreadable.isEmpty {
            print(
                "Some folders need Full Disk Access to size fully: \(growth.unreadable.map { BucketNaming.abbreviate($0) }.joined(separator: ", "))."
            )
        }
        if !caches.isEmpty {
            print("\nCaches and tool storage by allocated size")
            for cache in caches {
                let size = cache.size
                let qualifier = size.status == .ok ? "" : "at least "
                let change = cache.change.map { " (\(Format.diskChange($0)) over \(window))" } ?? ""
                print(
                    "  \(cache.guidance.name) · \(BucketNaming.abbreviate(size.path)) · \(qualifier)\(Format.disk(size.bytes))\(change)"
                )
                print("    \(cache.guidance.details)")
                if let preview = cache.guidance.preview { print("    Review: \(preview)") }
                if let cleanup = cache.guidance.cleanup { print("    Clean: \(cleanup)") }
            }
        }
        print("Sizes are allocated space; APFS clones and hard links can make them overcount.")
    }
}
