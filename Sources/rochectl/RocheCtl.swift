import ArgumentParser
import RocheCore

@main
struct RocheCtl: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rochectl",
        abstract: "Inspect Roche's samplers, database and detectors.",
        subcommands: [
            Sample.self, Status.self, Memory.self, Disk.self, Alerts.self, Replay.self, BacktestCommand.self, Size.self,
            Record.self,
            Doctor.self,
            Prune.self,
            DBPath.self,
            Bench.self,
        ]
    )
}

struct OutputOptions: ParsableArguments {
    @Flag(help: "Print JSON instead of text. Stdout then holds only the JSON payload.")
    var json = false
}
