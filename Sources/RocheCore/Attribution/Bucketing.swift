import Foundation

/// Folds a changed path into a bucket: the path truncated to a depth that names something a person would recognise
/// and could clean up. See engineering/decisions/bucketing.md.
public struct Bucketing: Sendable {
    public var home: String
    /// Paths under these prefixes are ignored entirely: Roche's own database, other volumes, the sealed system, and
    /// cloud folders whose placeholders would make the provider download them (or block) if walked.
    public var ignoredPrefixes: [String]

    /// Directory names that make their parent path a bucket of its own, wherever they appear.
    static let projectArtifacts: Set<String> = [
        "node_modules", ".venv", "venv", ".build", "DerivedData", "Pods", ".gradle",
    ]

    public init(home: String = NSHomeDirectory(), ignoredPrefixes: [String]? = nil) {
        self.home = home
        self.ignoredPrefixes =
            ignoredPrefixes ?? [
                home + "/Library/Application Support/Roche",
                home + "/Library/CloudStorage", home + "/Library/Mobile Documents", home + "/Library/Photos",
                "/Volumes", "/System", "/dev", "/home", "/net", "/Network",
                "/.fseventsd", "/.Spotlight-V100", "/.DocumentRevisions-V100", "/.TemporaryItems",
                "/private/var/db/fseventsd",
            ]
    }

    /// FSEvents on the data volume reports paths under `/System/Volumes/Data`; strip that to the familiar path.
    public static func normalize(_ path: String) -> String {
        var path = path
        if path.hasPrefix("/System/Volumes/Data/") { path.removeFirst("/System/Volumes/Data".count) }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Whether `rawPath` falls under an ignored prefix.
    public func isIgnored(_ rawPath: String) -> Bool {
        let path = Self.normalize(rawPath)
        return ignoredPrefixes.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    public func bucket(for rawPath: String, isCargoTarget: (String) -> Bool = { _ in false }) -> String? {
        if isIgnored(rawPath) { return nil }
        let path = Self.normalize(rawPath)
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return nil }

        // Keep a verified Cargo target together, including the generated files inside it.
        for index in parts.indices.dropFirst() {
            if Self.projectArtifacts.contains(parts[index]) { return join(parts.prefix(index + 1)) }
            if parts[index] == "target" {
                let candidate = join(parts.prefix(index + 1))
                if isCargoTarget(candidate) { return candidate }
            }
        }

        if path == home || path.hasPrefix(home + "/") {
            let homeDepth = home.split(separator: "/").count
            return homeBucket(Array(parts.dropFirst(homeDepth)))
        }
        return systemBucket(parts)
    }

    private func homeBucket(_ rel: [String]) -> String? {
        func keep(_ count: Int) -> String { home + (rel.isEmpty ? "" : "/" + rel.prefix(count).joined(separator: "/")) }
        guard let first = rel.first else { return nil }
        switch first {
        case "Library":
            guard rel.count >= 2 else { return keep(1) }
            switch rel[1] {
            case "pnpm" where rel.count >= 3 && rel[2] == "store":
                return keep(3)
            case "Developer":
                // ~/Library/Developer/Xcode/DerivedData, ~/Library/Developer/CoreSimulator, ...
                if rel.count >= 3, rel[2] == "Xcode" { return keep(min(rel.count, 4)) }
                return keep(min(rel.count, 3))
            case "Containers", "Group Containers", "Caches", "Logs", "Mail":
                return keep(min(rel.count, 3))
            case "Application Support":
                if rel.count >= 4, rel[2] == "MobileSync", rel[3] == "Backup" { return keep(4) }
                return keep(min(rel.count, 3))
            default:
                return keep(min(rel.count, 3))
            }
        case ".Trash", "Downloads", "Desktop", "Movies", "Music", "Pictures", "Public":
            return keep(1)
        case ".cache", ".cargo", ".rustup", ".gradle", ".m2", ".docker", ".local", ".colima", ".orbstack":
            return keep(min(rel.count, 2))
        default:
            if first.hasPrefix(".") { return keep(1) }
            // ~/Documents/<x>, ~/Developer/<repo>, ...
            return keep(min(rel.count, 2))
        }
    }

    private func systemBucket(_ parts: [String]) -> String? {
        func keep(_ count: Int) -> String { "/" + parts.prefix(count).joined(separator: "/") }
        switch parts[0] {
        case "Library":
            return keep(min(parts.count, 3))
        case "Applications":
            if let app = parts.firstIndex(where: { $0.hasSuffix(".app") }) { return keep(app + 1) }
            return keep(min(parts.count, 2))
        case "private":
            guard parts.count >= 2 else { return keep(1) }
            if parts[1] == "var", parts.count >= 3 {
                // /private/var/vm (swap and sleep image), /private/var/folders (per-user temp), /private/var/log ...
                return keep(3)
            }
            return keep(min(parts.count, 2))
        case "opt", "usr", "Users":
            return keep(min(parts.count, 3))
        default:
            return keep(min(parts.count, 2))
        }
    }

    private func join(_ parts: ArraySlice<String>) -> String { "/" + parts.joined(separator: "/") }
}
