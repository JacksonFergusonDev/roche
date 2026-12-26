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

    /// `ignoredPrefixes` as bytes, so checking an event's path allocates nothing.
    private let ignored: [[UInt8]]
    private let homeBytes: [UInt8]
    private let homeDepth: Int

    public init(home: String = NSHomeDirectory(), ignoredPrefixes: [String]? = nil) {
        self.home = home
        let prefixes =
            ignoredPrefixes ?? [
                home + "/Library/Application Support/Roche",
                home + "/Library/CloudStorage", home + "/Library/Mobile Documents", home + "/Library/Photos",
                "/Volumes", "/System", "/dev", "/home", "/net", "/Network",
                "/.fseventsd", "/.Spotlight-V100", "/.DocumentRevisions-V100", "/.TemporaryItems",
                "/private/var/db/fseventsd",
            ]
        self.ignoredPrefixes = prefixes
        ignored = prefixes.map { Array($0.utf8) }
        homeBytes = Array(home.utf8)
        homeDepth = home.split(separator: "/").count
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
        var path = rawPath
        return path.withUTF8 { isIgnored(bytes: Self.normalized($0)) }
    }

    /// How many of a batch's events fall in each bucket. A busy folder repeats in a batch, so each distinct path is
    /// bucketed once, and each possible Cargo target is checked once.
    public func counts(of paths: [String], isCargoTarget: (String) -> Bool = { _ in false }) -> [String: Int] {
        var repeats: [String: Int] = [:]
        repeats.reserveCapacity(paths.count)
        for path in paths { repeats[path, default: 0] += 1 }
        var targets: [String: Bool] = [:]
        var counts: [String: Int] = [:]
        for (path, count) in repeats {
            let bucket = bucket(for: path) { target in
                if let known = targets[target] { return known }
                let known = isCargoTarget(target)
                targets[target] = known
                return known
            }
            if let bucket { counts[bucket, default: 0] += count }
        }
        return counts
    }

    // This runs for every file event, millions an hour in a storm, so it works on the path's bytes and makes one
    // string, for the answer.
    public func bucket(for rawPath: String, isCargoTarget: (String) -> Bool = { _ in false }) -> String? {
        var path = rawPath
        return path.withUTF8 { raw -> String? in
            let bytes = Self.normalized(raw)
            if isIgnored(bytes: bytes) { return nil }

            var parts: [Range<Int>] = []
            parts.reserveCapacity(16)
            var start = 0
            for index in 0...bytes.count where index == bytes.count || bytes[index] == UInt8(ascii: "/") {
                if index > start { parts.append(start..<index) }
                start = index + 1
            }
            guard !parts.isEmpty else { return nil }
            // A relative path or doubled slashes don't come from FSEvents; tidy them up and start again.
            if bytes.first != UInt8(ascii: "/") || parts.reduce(0, { $0 + $1.count + 1 }) != bytes.count {
                let tidy = parts.map { String(decoding: bytes[$0], as: UTF8.self) }.joined(separator: "/")
                return bucket(for: "/" + tidy, isCargoTarget: isCargoTarget)
            }

            func keep(_ count: Int) -> String {
                String(decoding: bytes[..<parts[min(count, parts.count) - 1].upperBound], as: UTF8.self)
            }
            // Keep a verified Cargo target together, including the generated files inside it.
            for index in parts.indices.dropFirst() {
                let name = bytes[parts[index]]
                if Self.projectArtifacts.contains(where: { name.elementsEqual($0.utf8) }) { return keep(index + 1) }
                if name.elementsEqual("target".utf8) {
                    let candidate = keep(index + 1)
                    if isCargoTarget(candidate) { return candidate }
                }
            }

            if bytes.starts(with: homeBytes),
                bytes.count == homeBytes.count || bytes[homeBytes.count] == UInt8(ascii: "/")
            {
                guard parts.count > homeDepth else { return nil }
                let count = homeBucketDepth(bytes, parts[homeDepth...])
                return keep(homeDepth + count)
            }
            return keep(systemBucketDepth(bytes, parts))
        }
    }

    /// The path without the data volume prefix and trailing slashes.
    private static func normalized(_ raw: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        var slice = raw[...]
        if slice.starts(with: "/System/Volumes/Data/".utf8) {
            slice = slice.dropFirst("/System/Volumes/Data".utf8.count)
        }
        while slice.count > 1 && slice.last == UInt8(ascii: "/") { slice = slice.dropLast() }
        return UnsafeBufferPointer(rebasing: slice)
    }

    private func isIgnored(bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        ignored.contains { prefix in
            bytes.count >= prefix.count && bytes.starts(with: prefix)
                && (bytes.count == prefix.count || bytes[prefix.count] == UInt8(ascii: "/"))
        }
    }

    /// How many components below the home folder a bucket there keeps. `rel` isn't empty; more than it has means all.
    private func homeBucketDepth(_ bytes: UnsafeBufferPointer<UInt8>, _ rel: ArraySlice<Range<Int>>) -> Int {
        func name(_ offset: Int) -> Slice<UnsafeBufferPointer<UInt8>> { bytes[rel[rel.startIndex + offset]] }
        func matches(_ offset: Int, _ text: String) -> Bool {
            rel.count > offset && name(offset).elementsEqual(text.utf8)
        }
        let first = String(decoding: name(0), as: UTF8.self)
        switch first {
        case "Library":
            guard rel.count >= 2 else { return 1 }
            if matches(1, "pnpm"), matches(2, "store") { return 3 }
            // ~/Library/Developer/Xcode/DerivedData, ~/Library/Developer/CoreSimulator, ...
            if matches(1, "Developer"), matches(2, "Xcode") { return 4 }
            if matches(1, "Application Support"), matches(2, "MobileSync"), matches(3, "Backup") { return 4 }
            return 3
        case ".Trash", "Downloads", "Desktop", "Movies", "Music", "Pictures", "Public":
            return 1
        case ".cache", ".cargo", ".rustup", ".gradle", ".m2", ".docker", ".local", ".colima", ".orbstack":
            return 2
        default:
            // Other dot folders are one bucket; ~/Documents/<x>, ~/Developer/<repo>, ... are two deep.
            return first.hasPrefix(".") ? 1 : 2
        }
    }

    private func systemBucketDepth(_ bytes: UnsafeBufferPointer<UInt8>, _ parts: [Range<Int>]) -> Int {
        func matches(_ index: Int, _ text: String) -> Bool {
            parts.count > index && bytes[parts[index]].elementsEqual(text.utf8)
        }
        if matches(0, "Library") || matches(0, "opt") || matches(0, "usr") || matches(0, "Users") { return 3 }
        if matches(0, "Applications"),
            let app = parts.firstIndex(where: { bytes[$0].reversed().starts(with: ".app".utf8.reversed()) })
        {
            return app + 1
        }
        // /private/var/vm (swap and sleep image), /private/var/folders (per-user temp), /private/var/log ...
        if matches(0, "private"), matches(1, "var"), parts.count >= 3 { return 3 }
        return 2
    }
}
