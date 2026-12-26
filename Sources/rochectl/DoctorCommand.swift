import ArgumentParser
import Foundation
import RocheCore

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check that Roche can see what it should. Exits with status 1 when there's a problem.")
    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions

    struct Payload: Encodable {
        var databasePath: String
        var status: HealthSeverity
        var checks: [HealthCheck]
    }

    func run() async throws {
        // Only the app's own database says anything about the app that's running.
        let isDefault = database.url.standardizedFileURL == Store.defaultURL.standardizedFileURL
        // No process found by name still leaves the app running if its samples are fresh.
        let copies = isDefault ? SystemState.runningAppStarts() : []
        var input = await HealthInspector.input(
            databaseURL: database.url, now: Date().timeIntervalSince1970, lastWake: SystemState.lastWake(),
            appStatus: copies.min().map { .running(since: $0) })
        input.runningCopies = copies.count
        let report = Health.evaluate(input)
        if output.json {
            try Output.json(Payload(databasePath: database.url.path, status: report.status, checks: report.checks))
        } else {
            print(Self.render(report))
        }
        if report.status == .problem { throw ExitCode.failure }
    }

    static func render(_ report: HealthReport) -> String {
        let attention = report.attention
        let summary =
            attention.isEmpty
            ? "Roche is healthy." : "Roche needs attention (\(attention.count) of \(report.checks.count) checks)."
        let lines = (attention + report.checks.filter { $0.severity == .ok }).map { check in
            let label = check.severity.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)
            let action = check.action.map { "\n           \($0)" } ?? ""
            return "  \(label)\(check.message)\(action)"
        }
        return ([summary] + lines).joined(separator: "\n")
    }
}
