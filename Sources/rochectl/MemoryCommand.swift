import ArgumentParser
import Foundation
import RocheCore

struct Memory: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List app groups by memory footprint, with growth over 15 and 60 minutes.")

    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions
    @Option(help: "How many app groups to show.")
    var top = 10

    struct Payload: Encodable {
        var time: TimeInterval
        var skippedProcesses: Int
        var apps: [Row]
    }

    struct Row: Encodable {
        var group: AppGroup
        var growth: AppGrowth?
    }

    func run() async throws {
        let (processes, skipped) = DarwinProcessSampler().read()
        let now = Date().timeIntervalSince1970
        let groups = AppGrouping.topGroups(processes, limit: top)
        let current = AppSample(time: now, groups: groups, skippedProcesses: skipped)
        let history: [AppSample]
        if FileManager.default.fileExists(atPath: database.url.path),
            let store = try await Store.forReading(database.url)
        {
            history = try await store.appSamples(since: now - 3600 - 600)
        } else {
            history = []
        }
        let growth = AppGrowth.compute(current: current, history: history)

        if output.json {
            try Output.json(
                Payload(
                    time: now, skippedProcesses: skipped,
                    apps: groups.map { Row(group: $0, growth: growth[$0.key]) }))
            return
        }
        print(MemoryTable.render(groups, growth: growth))
        if history.isEmpty {
            print("\nNo history yet, so growth is unknown. Growth appears once the Roche app has been running.")
        }
        if skipped > 0 { print("\n\(skipped) processes belong to other users or root and are not counted.") }
    }
}
