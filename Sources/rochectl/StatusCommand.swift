import ArgumentParser
import Foundation
import RocheCore

struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show current state from the database: detector states, latest samples and the disk forecast.")
    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions

    struct Payload: Encodable {
        var databasePath: String
        var databaseBytes: UInt64
        var schemaVersion: Int
        var rows: [String: Int]
        var state: [String: String]
        var memory: MemorySample?
        var apps: AppSample?
        var disk: DiskSample?
        var forecast: DiskForecast?
    }

    func run() async throws {
        guard let store = try await database.openForReading() else { return }
        let now = Date().timeIntervalSince1970
        let disk = try await store.diskSamples(since: now - 3600)
        let payload = Payload(
            databasePath: store.url.path,
            databaseBytes: store.fileSize(),
            schemaVersion: await store.schemaVersion,
            rows: try await store.tableCounts(),
            state: try await store.allState(),
            memory: try await store.latestMemorySample(),
            apps: try await store.latestAppSample(),
            disk: try await store.latestDiskSample(),
            forecast: DiskForecaster().forecast(disk, now: now)
        )
        if output.json { return try Output.json(payload) }

        print(
            "Database  \(payload.databasePath) (\(Format.disk(payload.databaseBytes)), schema \(payload.schemaVersion))"
        )
        if let memory = payload.memory {
            print(
                "Memory    pressure \(memory.pressure), swap \(Format.rate(memory.swapRate)), as of \(Describe.age(memory.time, now: now))"
            )
        } else {
            print("Memory    no samples yet")
        }
        if let detector = payload.state["thrashing.state"] { print("Thrashing \(detector)") }
        if let disk = payload.disk {
            print(
                "Disk      \(Format.disk(disk.availableBytes)) free of \(Format.disk(disk.totalBytes)) (\(Format.disk(disk.importantAvailableBytes)) incl. purgeable), as of \(Describe.age(disk.time, now: now))"
            )
        } else {
            print("Disk      no samples yet")
        }
        if let forecast = payload.forecast { print("Forecast  \(Describe.forecast(forecast))") }
        if let detector = payload.state["disk.state"] { print("Disk alert \(detector)") }
        if let apps = payload.apps, !apps.groups.isEmpty {
            print("\nTop apps as of \(Describe.age(apps.time, now: now))")
            print(MemoryTable.render(Array(apps.groups.prefix(5)), growth: [:]))
        }
    }
}

enum Describe {
    static func age(_ time: TimeInterval, now: TimeInterval) -> String {
        let seconds = max(0, now - time)
        if seconds < 90 { return "\(Int(seconds))s ago" }
        if seconds < 5400 { return "\(Int(seconds / 60))m ago" }
        return "\(Int(seconds / 3600))h ago"
    }

    static func forecast(_ forecast: DiskForecast) -> String {
        var parts: [String] = []
        if let rate = forecast.fallingRate {
            parts.append("falling \(Format.disk(rate * 3600))/hour")
        } else {
            parts.append("not falling")
        }
        if let full = forecast.timeToFull { parts.append("full in \(Format.duration(full))") }
        return parts.joined(separator: ", ")
    }
}
