import ArgumentParser
import Foundation
import RocheCore
import Synchronization

struct Size: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Size a directory with Roche's getattrlistbulk sizer and print the time taken.")
    @OptionGroup var output: OutputOptions
    @Argument(help: "The directory to size.")
    var path: String
    @Flag(help: "Also run `du -sk -x` and compare.")
    var compareDu = false
    @Option(help: "Give up after this many seconds in one folder, as the app does.")
    var stuckLimit: Double = 30

    struct Payload: Encodable {
        var result: SizeResult
        var duBytes: UInt64?
        var duSeconds: Double?
        var cacheGuidance: CacheGuidance?
    }

    /// Sizes under the same watchdog the app uses, so a folder that blocks (a stalled file provider) can't hang the
    /// command. Returns nil, after saying where it got stuck, when the walk stops making progress.
    private func sizeWithWatchdog(_ path: String) -> SizeResult? {
        let progress = SizingProgress()
        let limit = stuckLimit
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let result = await Watchdog.run(
                name: "rochectl size", interval: .milliseconds(500),
                isStuck: { progress.stuck(longerThan: limit) != nil },
                work: {
                    var walk = SizingWalk(path: path)
                    walk.run(until: nil, progress: progress)
                    return walk.result
                })
            box.set(result)
            done.signal()
        }
        done.wait()
        guard let result = box.get() else {
            let stuck = progress.stuck(longerThan: limit) ?? path
            FileHandle.standardError.write(Data("Gave up: stuck for \(Int(limit)) s opening \(stuck)\n".utf8))
            return nil
        }
        return result
    }

    func run() throws {
        let expanded = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        guard let result = sizeWithWatchdog(expanded) else {
            throw ExitCode.failure
        }
        let catalog = CacheCatalog(access: FolderAccess.current())
        let guidance = result.status == .missing ? nil : catalog.guidance(for: expanded)
        var payload = Payload(result: result, cacheGuidance: guidance)
        if compareDu {
            let start = Date()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
            process.arguments = ["-skx", expanded]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            payload.duSeconds = Date().timeIntervalSince(start)
            payload.duBytes = String(decoding: data, as: UTF8.self).split(separator: "\t").first
                .flatMap { UInt64($0) }.map { $0 * 1024 }
        }
        if output.json { return try Output.json(payload) }

        print(
            "\(Format.disk(result.bytes)) (\(result.bytes) bytes) in \(result.files) files and \(result.directories) folders, \(String(format: "%.3f", result.elapsed)) s"
        )
        if result.status == .missing { print("The folder doesn't exist.") }
        if result.unreadableDirectories > 0 {
            print(
                "\(result.unreadableDirectories) folders couldn't be read. Giving your terminal Full Disk Access lets Roche-style sizing see them."
            )
        }
        if let guidance {
            print(guidance.details)
            if let preview = guidance.preview { print("Review: \(preview)") }
            if let cleanup = guidance.cleanup { print("Clean: \(cleanup)") }
        }
        if let du = payload.duBytes, let seconds = payload.duSeconds {
            let difference = Double(Int64(result.bytes) - Int64(du)) / Double(max(du, 1)) * 100
            print(
                "du -skx: \(Format.disk(du)) (\(du) bytes), \(String(format: "%.3f", seconds)) s; difference \(String(format: "%+.2f", difference))%"
            )
        }
    }
}

/// Hands the watchdog's result from the detached task back to the synchronous command.
private final class ResultBox: Sendable {
    private let value = Mutex<SizeResult?>(nil)
    func set(_ result: SizeResult?) { value.withLock { $0 = result } }
    func get() -> SizeResult? { value.withLock { $0 } }
}
