import ArgumentParser
import RocheCore

@main
struct RocheCtl: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rochectl",
        abstract: "Inspect Roche's samplers, database and detectors.",
        subcommands: []
    )
}
