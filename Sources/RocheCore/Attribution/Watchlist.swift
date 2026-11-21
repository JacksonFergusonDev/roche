import Foundation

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

    static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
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
