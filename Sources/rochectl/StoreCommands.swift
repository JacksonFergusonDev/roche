import ArgumentParser
import Foundation
import RocheCore

struct DatabaseOptions: ParsableArguments {
    @Option(help: "Path to the database. Defaults to the one the Roche app writes.")
    var db: String?

    var url: URL { db.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? Store.defaultURL }

    /// Opens the database for reading if it has any history. Returns nil (after telling the user) when there is none
    /// yet.
    func openForReading() async throws -> Store? {
        if FileManager.default.fileExists(atPath: url.path), let store = try await Store.forReading(url) {
            return store
        }
        noHistory()
        return nil
    }

    func noHistory() {
        Output.note("No database at \(url.path) yet. Start the Roche app to begin recording.")
    }
}

struct DBPath: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "db-path", abstract: "Print the database path.")
    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions

    func run() throws {
        if output.json { try Output.json(["path": database.url.path]) } else { print(database.url.path) }
    }
}

struct Prune: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Roll up complete hours and delete data past retention. The app does this hourly.")
    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions

    func run() async throws {
        guard FileManager.default.fileExists(atPath: database.url.path) else { return database.noHistory() }
        let store = try Store(maintaining: database.url)
        let before = store.fileSize()
        let report = try await store.prune(now: Date().timeIntervalSince1970)
        try await store.optimize()
        if output.json {
            try Output.json(report)
        } else {
            print(
                "Deleted \(report.rowsDeleted) rows and rolled up \(report.hoursRolledUp) hours. Database: \(Format.disk(before)) before, \(Format.disk(store.fileSize())) now."
            )
        }
    }
}
