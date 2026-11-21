import ArgumentParser
import Foundation
import RocheCore

struct Record: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Record raw memory, app and disk samples to a fixture file (JSON lines).",
        discussion:
            "Samples follow the app's schedule: memory every 5 s, apps every 60 s (10 s under pressure), disk every 60 s."
    )

    @OptionGroup var output: OutputOptions
    @Option(help: "How long to record, for example 10m or 1h.")
    var duration = "10m"
    @Option(help: "The fixture file to write.")
    var out: String
    @Option(help: "How many app groups to keep per sample.")
    var top = 20

    func run() async throws {
        guard let seconds = DurationParser.seconds(duration), seconds > 0 else {
            throw ValidationError("Can't read duration \(duration). Use forms like 90s, 10m or 1h.")
        }
        let url = URL(fileURLWithPath: out)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        let memorySampler = DarwinMemorySampler()
        let processSampler = DarwinProcessSampler()
        let diskSampler = VolumeDiskSampler()
        let schedule = SamplingSchedule()
        var previous = try memorySampler.read()
        var lastApps: TimeInterval?
        var lastDisk: TimeInterval?
        var count = 0
        let end = Date().addingTimeInterval(seconds)
        Output.note("Recording to \(url.path) for \(duration). Press Ctrl-C to stop early.")

        while Date() < end {
            try await Task.sleep(for: .seconds(schedule.memoryInterval))
            let reading = try memorySampler.read()
            if let sample = MemorySample(from: previous, to: reading) {
                try handle.write(contentsOf: FixtureCodec.encodeLine(.memory(sample)))
                count += 1
            }
            previous = reading
            if schedule.appsDue(now: reading.time, last: lastApps, pressure: reading.pressure) {
                let (processes, skipped) = processSampler.read()
                let apps = AppSample(
                    time: reading.time, groups: AppGrouping.topGroups(processes, limit: top),
                    skippedProcesses: skipped)
                try handle.write(contentsOf: FixtureCodec.encodeLine(.apps(apps)))
                lastApps = reading.time
                count += 1
            }
            if schedule.diskDue(now: reading.time, last: lastDisk) {
                try handle.write(contentsOf: FixtureCodec.encodeLine(.disk(try diskSampler.read())))
                lastDisk = reading.time
                count += 1
            }
        }
        if output.json {
            try Output.json(["path": url.path, "records": String(count), "duration": duration])
        } else {
            Output.note("Wrote \(count) records.")
        }
    }
}
