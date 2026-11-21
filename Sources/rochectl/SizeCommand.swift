import ArgumentParser
import Foundation
import RocheCore

struct Size: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Size a directory with Roche's getattrlistbulk sizer and print the time taken.")
    @OptionGroup var output: OutputOptions
    @Argument(help: "The directory to size.")
    var path: String
    @Flag(help: "Also run `du -sk -x` and compare.")
    var compareDu = false

    struct Payload: Encodable {
        var result: SizeResult
        var duBytes: UInt64?
        var duSeconds: Double?
    }

    func run() throws {
        let expanded = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        let result = BulkDirectorySizer().size(expanded, deadline: nil)
        var payload = Payload(result: result)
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
        if let du = payload.duBytes, let seconds = payload.duSeconds {
            let difference = Double(Int64(result.bytes) - Int64(du)) / Double(max(du, 1)) * 100
            print(
                "du -skx: \(Format.disk(du)) (\(du) bytes), \(String(format: "%.3f", seconds)) s; difference \(String(format: "%+.2f", difference))%"
            )
        }
    }
}
