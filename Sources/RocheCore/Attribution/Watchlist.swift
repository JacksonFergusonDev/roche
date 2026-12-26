import Foundation
import Synchronization

/// Expands watchlist entries into concrete folders.
public enum Watchlist {
    /// `~` expands to the home folder, `brew:cache` to Homebrew's cache (when known), and a `*` component to each
    /// subdirectory at that level (one directory listing, not a walk).
    public static func expand(
        _ entries: [String], home: String = NSHomeDirectory(), brewCache: String? = nil,
        list: (String) -> [String] = Watchlist.subdirectories
    ) -> [String] {
        var result: [String] = []
        for entry in entries {
            if entry == "brew:cache" {
                if let brewCache { result.append(brewCache) }
                continue
            }
            let path = BucketNaming.expand(entry, home: home)
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            var prefixes = [""]
            for part in parts.dropFirst() {
                if part == "*" {
                    prefixes = prefixes.flatMap { prefix in list(prefix).map { prefix + "/" + $0 } }
                } else {
                    prefixes = prefixes.map { $0 + "/" + part }
                }
            }
            result.append(contentsOf: prefixes)
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    public static func subdirectories(_ path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { name in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path + "/" + name, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }.sorted()
    }

    /// Runs `brew --cache` once. Returns nil when Homebrew isn't installed.
    public static func resolveBrewCache() -> String? {
        for brew in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
        where FileManager.default.isExecutableFile(atPath: brew) {
            if let output = try? run(brew, ["--cache"]) {
                let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty { return path }
            }
        }
        return nil
    }

    /// Runs a helper and returns its output. A helper that doesn't exit within `timeout` is terminated, then killed,
    /// and the call throws: `tmutil` waits on backupd and `brew` on the network, and neither may hold up Roche.
    static func run(
        _ executable: String, _ arguments: [String], timeout: TimeInterval = 30, outputGrace: TimeInterval = 5
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        // Read on another thread: a full pipe would otherwise stop the helper, and a helper that never exits would
        // keep this one waiting. It has its own thread because a shared queue can be starved on a busy Mac.
        let output = Mutex(Data())
        let read = DispatchSemaphore(value: 0)
        let handle = pipe.fileHandleForReading
        let reader = Thread {
            let data = handle.readDataToEndOfFile()
            output.withLock { $0 = data }
            read.signal()
        }
        reader.name = "Roche helper output"
        reader.qualityOfService = .userInitiated
        reader.start()

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw HelperTimeout(executable: executable, timeout: timeout)
        }
        // A grandchild can keep the pipe open after the helper exits; don't wait on it for long. Unread output isn't
        // empty output: returning "" here would count as no local snapshots.
        if read.wait(timeout: .now() + outputGrace) == .timedOut {
            throw HelperTimeout(executable: executable, timeout: timeout)
        }
        return String(decoding: output.withLock { $0 }, as: UTF8.self)
    }
}

public struct HelperTimeout: Error, CustomStringConvertible {
    public var executable: String
    public var timeout: TimeInterval
    public var description: String { "\(executable) didn't finish within \(Int(timeout)) seconds" }
}

/// Counts APFS local snapshots with `tmutil listlocalsnapshots /`.
public enum LocalSnapshots {
    public static func parse(_ output: String) -> Int {
        output.split(separator: "\n").filter { $0.hasPrefix("com.apple.") }.count
    }

    public static func count() -> Int? {
        guard let output = try? Watchlist.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]) else { return nil }
        return parse(output)
    }
}
