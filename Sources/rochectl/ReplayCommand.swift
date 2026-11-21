import ArgumentParser
import Foundation
import RocheCore

struct Replay: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run the detectors over a recorded fixture and print the alerts they would raise.")

    @OptionGroup var output: OutputOptions
    @Argument(help: "A fixture file written by `rochectl record` (JSON lines).")
    var fixture: String
    @Option(help: "Override the thrashing swap threshold, in MB/s.")
    var swapThreshold: Double?
    @Flag(help: "Also list detector state changes.")
    var transitions = false

    func run() throws {
        let records = try FixtureCodec.load(URL(fileURLWithPath: (fixture as NSString).expandingTildeInPath))
        var settings = RocheSettings()
        if let swapThreshold { settings.thrashing.swapRate = swapThreshold * 1024 * 1024 }
        let result = RocheCore.Replay.run(records, settings: settings)
        if output.json { return try Output.json(result) }

        print(
            "\(result.records) records over \(Format.duration(result.duration).replacingOccurrences(of: "about ", with: "")); peak 45 s swap average \(Format.rate(result.peakWindowSwapRate))."
        )
        if transitions {
            for transition in result.transitions {
                print("  \(Self.clock(transition.offset))  \(transition.detector) → \(transition.state)")
            }
        }
        if result.events.isEmpty {
            print("No alerts.")
            return
        }
        for event in result.events {
            print("\n\(Self.clock(event.offset))  \(event.message.title)")
            print("          \(event.message.body)")
            print("          [\(event.message.actionTitles.joined(separator: "] ["))]")
        }
    }

    static func clock(_ offset: TimeInterval) -> String {
        let seconds = Int(offset)
        return String(format: "+%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}
