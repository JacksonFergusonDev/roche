import ArgumentParser
import Foundation
import RocheCore

struct Alerts: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List the alerts Roche raised.")
    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions
    @Option(help: "How far back to look, for example 24h or 7d.")
    var since = "24h"

    func run() async throws {
        guard let seconds = DurationParser.seconds(since) else {
            throw ValidationError("Can't read \(since). Use forms like 90m, 24h or 7d.")
        }
        guard let store = try await database.openForReading() else { return }
        let alerts = try await store.alerts(since: Date().timeIntervalSince1970 - seconds)
        if output.json { return try Output.json(alerts) }
        if alerts.isEmpty {
            print("No alerts in the last \(since).")
            return
        }
        for alert in alerts {
            let time = Date(timeIntervalSince1970: alert.time).formatted(date: .abbreviated, time: .shortened)
            print("\(time)  [\(alert.kind)] \(alert.title)")
            print("    \(alert.body)")
        }
    }
}
