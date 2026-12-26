import ArgumentParser
import Foundation
import RocheCore

struct Sample: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Take one live reading of every signal and print it.")

    @OptionGroup var output: OutputOptions
    @Option(help: "Seconds between the two memory readings used to compute rates.")
    var interval: Double = 1
    @Option(help: "How many app groups to include.")
    var top = 10

    struct Payload: Encodable {
        var memory: MemorySample
        var swapTotalBytes: UInt64
        var apps: AppSample
        var disk: DiskSample
    }

    func run() async throws {
        let memorySampler = DarwinMemorySampler()
        let first = try memorySampler.read()
        try await Task.sleep(for: .seconds(max(0.1, interval)))
        let second = try memorySampler.read()
        guard let memory = MemorySample(from: first, to: second) else { throw SamplingError("clock went backwards") }
        let (processes, skipped) = DarwinProcessSampler().read()
        let apps = AppSample(
            time: second.time, groups: AppGrouping.topGroups(processes, limit: top), skippedProcesses: skipped)
        let disk = try VolumeDiskSampler().read()

        if output.json {
            try Output.json(Payload(memory: memory, swapTotalBytes: second.swapTotalBytes, apps: apps, disk: disk))
            return
        }
        print("Memory")
        print(
            Output.table(
                [
                    ["  Pressure", memory.pressure.description],
                    ["  Swap in / out", "\(Format.rate(memory.swapInRate)) / \(Format.rate(memory.swapOutRate))"],
                    [
                        "  Compress / decompress",
                        "\(Format.rate(memory.compressionRate)) / \(Format.rate(memory.decompressionRate))",
                    ],
                    ["  Page ins", Format.rate(memory.pageInRate)],
                    ["  Compressor", Format.memory(memory.compressorBytes)],
                    [
                        "  Swap used",
                        "\(Format.memory(memory.swapUsedBytes)) of \(Format.memory(second.swapTotalBytes))",
                    ],
                    ["  Physical memory", Format.memory(memory.physicalBytes)],
                ]))
        print("\nTop apps (\(skipped) processes not readable)")
        print(MemoryTable.render(apps.groups, growth: [:]))
        print("\nDisk")
        print(
            Output.table([
                ["  Free now", Format.disk(disk.availableBytes)],
                ["  Free incl. purgeable", Format.disk(disk.importantAvailableBytes)],
                ["  Total", Format.disk(disk.totalBytes)],
            ]))
    }
}

enum MemoryTable {
    static func render(
        _ groups: [AppGroup], growth: [String: AppGrowth], origins: [String: ProcessOrigin] = [:]
    ) -> String {
        var rows = [["  App", "Footprint", "Procs", "15 min", "60 min"]]
        if !origins.isEmpty { rows[0].append("From") }
        for group in groups {
            let change = growth[group.key]
            rows.append([
                "  " + group.name,
                Format.memory(group.footprintBytes),
                String(group.processCount),
                change?.change15m.map(Format.memoryChange) ?? "-",
                change?.change60m.map(Format.memoryChange) ?? "-",
            ])
            if let origin = origins[group.key]?.summary { rows[rows.count - 1].append(origin) }
        }
        return Output.table(rows, rightAligned: [1, 2, 3, 4])
    }
}
