import Foundation

/// How much one bucket grew over a window.
public struct BucketGrowth: Codable, Sendable, Equatable {
    public var path: String
    public var startBytes: UInt64
    public var endBytes: UInt64
    public var status: BucketStatus
    /// Set when several folders are reported as one, such as a project's worktrees. `path` is then the folder that
    /// holds them.
    public var name: String?
    /// How many folders a named entry combines.
    public var folders: Int?

    public init(
        path: String, startBytes: UInt64, endBytes: UInt64, status: BucketStatus = .ok, name: String? = nil,
        folders: Int? = nil
    ) {
        self.name = name
        self.folders = folders
        self.path = path
        self.startBytes = startBytes
        self.endBytes = endBytes
        self.status = status
    }

    public var change: Int64 { Int64(clamping: endBytes) - Int64(clamping: startBytes) }
    public var displayName: String { name ?? BucketNaming.displayName(path) }
}

/// Buckets ranked by growth over a window, against how much free space fell in that window.
public struct GrowthReport: Codable, Sendable, Equatable {
    public var window: TimeInterval
    public var buckets: [BucketGrowth]
    /// How far free space fell over the window (negative when it rose).
    public var freeDrop: Int64
    /// Buckets that couldn't be read fully in the window (for the Full Disk Access hint).
    public var unreadable: [String]

    public init(window: TimeInterval, buckets: [BucketGrowth], freeDrop: Int64, unreadable: [String] = []) {
        self.window = window
        self.buckets = buckets
        self.freeDrop = freeDrop
        self.unreadable = unreadable
    }

    /// Total growth of the buckets that grew.
    public var explained: Int64 { buckets.map(\.change).filter { $0 > 0 }.reduce(0, +) }

    public var growing: [BucketGrowth] { buckets.filter { $0.change > 0 } }

    public static let windows: [TimeInterval] = [3600, 3 * 3600, 6 * 3600, 24 * 3600]

    /// Lists buckets by size increase over `window` ending at `now`, using the earliest and latest size samples
    /// inside the window. A folder that was created inside the window, and so held nothing when it started, grew from
    /// zero, even with a single sample. A missing folder counts as empty.
    public static func compute(
        window: TimeInterval, now: TimeInterval, sizes: [BucketSize], disk: [DiskSample]
    ) -> GrowthReport {
        let start = now - window
        var byPath: [String: (first: BucketSize, last: BucketSize, unreadable: Bool)] = [:]
        for size in sizes where size.time >= start && size.time <= now {
            if var entry = byPath[size.path] {
                if size.time < entry.first.time { entry.first = size }
                if size.time >= entry.last.time { entry.last = size }
                entry.unreadable = entry.unreadable || size.status == .unreadable
                byPath[size.path] = entry
            } else {
                byPath[size.path] = (size, size, size.status == .unreadable)
            }
        }
        let buckets = byPath.values.compactMap { entry -> BucketGrowth? in
            let new = wasCreated(entry.first, since: start)
            guard new || entry.first.time < entry.last.time else { return nil }
            func bytes(_ size: BucketSize) -> UInt64 { size.status == .missing ? 0 : size.bytes }
            return BucketGrowth(
                path: entry.first.path, startBytes: new ? 0 : bytes(entry.first), endBytes: bytes(entry.last),
                status: entry.last.status)
        }
        let combined = WorktreeRollup.apply(Self.removingNested(buckets))
            .sorted { ($0.change, $1.path) > ($1.change, $0.path) }

        let inWindow = disk.filter { $0.time >= start && $0.time <= now }
        let drop: Int64
        if let first = inWindow.first, let last = inWindow.last {
            drop = Int64(clamping: first.availableBytes) - Int64(clamping: last.availableBytes)
        } else {
            drop = 0
        }
        let unreadable = byPath.filter(\.value.unreadable).map(\.key).sorted()
        return GrowthReport(window: window, buckets: combined, freeDrop: drop, unreadable: unreadable)
    }

    /// Whether the earliest sample in a window shows the folder was created inside it. An app bundle is left out,
    /// since an update replaces the whole folder with a new one.
    static func wasCreated(_ first: BucketSize, since start: TimeInterval) -> Bool {
        guard let created = first.created, !first.path.hasSuffix(".app") else { return false }
        return created >= start
    }

    /// The window among `windows` that best explains the drop: the one where the most of the free-space drop is
    /// accounted for by bucket growth. Within 10% of the best, the shorter window wins, since it's more specific.
    public static func best(now: TimeInterval, sizes: [BucketSize], disk: [DiskSample]) -> GrowthReport {
        let reports = windows.map { compute(window: $0, now: now, sizes: sizes, disk: disk) }
        func score(_ report: GrowthReport) -> Int64 { max(0, min(report.explained, max(report.freeDrop, 0))) }
        let top = reports.map(score).max() ?? 0
        if top == 0 {
            return reports.max { ($0.freeDrop, -$0.window) < ($1.freeDrop, -$1.window) } ?? reports[1]
        }
        return reports.first { Double(score($0)) >= Double(top) * 0.9 } ?? reports[1]
    }

    /// When a bucket and one inside it were both measured, keep the inner one only if it grew and explains most of the
    /// outer one's growth (all of it, when the outer one didn't grow); otherwise keep the outer one. Avoids counting
    /// the same bytes twice.
    ///
    /// In byte order, every path starting with "folder/" forms one contiguous run, found by binary search. That keeps
    /// this near-linear with the 400 or so buckets a real Mac has; the direct rule was cubic and cost a quarter second.
    static func removingNested(_ buckets: [BucketGrowth]) -> [BucketGrowth] {
        let order = buckets.indices.sorted { buckets[$0].path.utf8.lexicographicallyPrecedes(buckets[$1].path.utf8) }
        let keys = order.map { Array(buckets[$0].path.utf8) }
        var removed = Set<String>()
        for outer in buckets {
            let prefix = Array((outer.path + "/").utf8)
            var low = 0
            var high = keys.count
            while low < high {
                let mid = (low + high) / 2
                if keys[mid].lexicographicallyPrecedes(prefix) { low = mid + 1 } else { high = mid }
            }
            var inner: [BucketGrowth] = []
            while low < keys.count, keys[low].starts(with: prefix) {
                inner.append(buckets[order[low]])
                low += 1
            }
            guard !inner.isEmpty else { continue }
            let innerGrowth = inner.map(\.change).filter { $0 > 0 }.reduce(0, +)
            if innerGrowth > 0, Double(innerGrowth) >= Double(max(outer.change, 0)) * 0.8 {
                removed.insert(outer.path)
            } else {
                removed.formUnion(inner.map(\.path))
            }
        }
        return buckets.filter { !removed.contains($0.path) }
    }
}

/// Short names for bucket paths in messages.
public enum BucketNaming {
    /// "CoreSimulator", "Downloads", "myrepo/node_modules", "Caches/com.apple.Safari".
    public static func displayName(_ path: String) -> String {
        if path.hasSuffix("/Library/Group Containers/HUAQ24HBR6.dev.orbstack") { return "OrbStack" }
        let components = path.split(separator: "/").map(String.init)
        guard let last = components.last else { return path }
        let generic: Set<String> = [
            "node_modules", "Caches", "Cache", "cache", ".cache", "Data", "Library", "registry", "Backup", "build",
            "target", ".build", "DerivedData",
        ]
        if components.count >= 2, generic.contains(last) || last.hasPrefix(".") {
            return components[components.count - 2] + "/" + last
        }
        if components.count >= 2, components[components.count - 2] == "Caches" {
            return "Caches/" + last
        }
        return last
    }

    /// Replaces the home folder prefix with `~`.
    public static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Expands a leading `~` to the home folder.
    public static func expand(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }
}
