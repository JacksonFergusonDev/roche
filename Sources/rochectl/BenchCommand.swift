import ArgumentParser
import Foundation
import RocheCore

struct Bench: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Time the samplers, to check Roche stays cheap.", shouldDisplay: false)
    @Option var iterations = 20

    func run() throws {
        let memory = DarwinMemorySampler()
        let processes = DarwinProcessSampler()
        let disk = VolumeDiskSampler()
        func time(_ label: String, _ body: () throws -> Void) rethrows {
            let clock = ContinuousClock()
            var total = Duration.zero
            for _ in 0..<iterations { total += try clock.measure(body) }
            print("\(label): \(total / iterations) per call")
        }
        try time("memory") { _ = try memory.read() }
        time("processes (cold cache first)") { _ = processes.read() }
        try time("disk") { _ = try disk.read() }
    }
}
