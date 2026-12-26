import Foundation

/// Works out where command-line app groups came from, by walking up from each process to the app that started it and
/// reading the folder it works in. What it learns about a process is kept for as long as the process runs.
public struct OriginResolver: Sendable {
    /// The most processes of one group looked at, largest first. The rest count as unknown.
    static let maximumProcesses = 64
    static let maximumDepth = 32
    /// A share of a group's memory below this doesn't count as a project it is spread over.
    static let smallestShare = 0.05
    /// From this share of a group's memory one app or project speaks for all of it, and from half for most of it.
    static let nearlyAll = 0.8
    static let longestName = 32

    private struct Key: Hashable {
        var pid: Int32
        var start: UInt64?
    }

    private struct Found {
        var app: String?
        var project: Project?
    }

    private let inspector: any ProcessInspector
    private let finder: ProjectFinder
    private let home: String
    private var cache: [Key: Found] = [:]
    private var fullDiskAccess = false

    public init(
        inspector: any ProcessInspector = DarwinProcessInspector(), files: any ProjectFiles = DiskProjectFiles(),
        home: String = NSHomeDirectory()
    ) {
        self.inspector = inspector
        self.home = home
        finder = ProjectFinder(home: home, files: files)
    }

    /// Origins by group key, for the command-line groups among `groups`. Pass only the groups you're about to show,
    /// with the processes they were made from.
    public mutating func origins(
        for groups: [AppGroup], processes: [ProcessRecord], fullDiskAccess: Bool
    ) -> [String: ProcessOrigin] {
        // What could be read depends on the access, so what was found without it is looked up again.
        if fullDiskAccess != self.fullDiskAccess { cache.removeAll() }
        self.fullDiskAccess = fullDiskAccess
        let wanted = Set(groups.filter { !$0.isApp }.map(\.key))
        guard !wanted.isEmpty else { return [:] }
        var members: [String: [ProcessRecord]] = [:]
        var running = Set<Key>()
        for process in processes {
            running.insert(Key(pid: process.pid, start: process.startAbsTime))
            let key = AppGrouping.group(forPath: process.path).key
            if wanted.contains(key) { members[key, default: []].append(process) }
        }
        cache = cache.filter { running.contains($0.key) }
        return members.compactMapValues { origin(of: $0) }
    }

    private mutating func origin(of members: [ProcessRecord]) -> ProcessOrigin? {
        let total = Double(members.reduce(0) { $0 + $1.footprintBytes })
        guard total > 0 else { return nil }
        var apps: [String: Double] = [:]
        var projects: [String: Double] = [:]
        var worktrees: [String: [String?: Double]] = [:]
        var names: [String: String] = [:]
        let largest = members.sorted { ($0.footprintBytes, $1.pid) > ($1.footprintBytes, $0.pid) }
        for process in largest.prefix(Self.maximumProcesses) {
            guard let found = found(for: process) else { continue }
            let share = Double(process.footprintBytes) / total
            if let app = found.app { apps[app, default: 0] += share }
            if let project = found.project {
                projects[project.key, default: 0] += share
                worktrees[project.key, default: [:]][project.worktree, default: 0] += share
                names[project.key] = project.name
            }
        }

        var origin = ProcessOrigin()
        if let app = apps.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), app.value >= 0.5 {
            origin.app = Self.shortened(app.key)
            origin.mostlyApp = app.value < Self.nearlyAll
        }
        if let top = projects.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), top.value >= 0.5 {
            origin.project = label(names[top.key] ?? "", worktrees: worktrees[top.key] ?? [:], share: top.value)
            origin.mostlyProject = top.value < Self.nearlyAll
        } else if projects.values.reduce(0, +) >= 0.5 {
            let count = projects.values.filter { $0 >= Self.smallestShare }.count
            if count > 1 { origin.projectCount = count }
        }
        return origin.summary == nil ? nil : origin
    }

    /// "my-app", "my-app worktree fix-login" when one worktree holds nearly all of it, or "my-app worktrees".
    private func label(_ name: String, worktrees: [String?: Double], share: Double) -> String {
        let name = Self.shortened(name)
        guard let top = worktrees.max(by: { $0.value < $1.value }) else { return name }
        if top.value >= share * Self.nearlyAll {
            return top.key.map { "\(name) worktree \(Self.shortened($0))" } ?? name
        }
        return "\(name) worktrees"
    }

    static func shortened(_ name: String) -> String {
        guard name.count > longestName else { return name }
        return name.prefix(longestName / 2) + "…" + name.suffix(longestName / 2 - 1)
    }

    private mutating func found(for process: ProcessRecord) -> Found? {
        let key = Key(pid: process.pid, start: process.startAbsTime)
        if let cached = cache[key] { return cached }
        guard let found = walk(from: process) else { return nil }
        cache[key] = found
        return found
    }

    /// Nil when the process that was sampled has exited, including when its pid now belongs to another one.
    private func walk(from process: ProcessRecord) -> Found? {
        guard var child = inspector.details(process.pid), inspector.path(process.pid) == process.path else {
            return nil
        }
        var found = Found()
        let access = FolderAccess(home: home, fullDiskAccess: fullDiskAccess)
        var searching = true
        func search(_ pid: Int32) {
            guard searching else { return }
            switch inspector.workingDirectory(pid).map({ finder.find($0, access: access) }) ?? .none {
            case .project(let project):
                found.project = project
                searching = false
            case .elsewhere: break
            case .none: searching = false
            }
        }
        search(process.pid)

        // A parent can't have started after its child; one that did has taken over an exited parent's pid.
        var childStart = child.startTime
        var visited: Set<Int32> = [process.pid]
        /// An app bundle tucked inside another program's files, such as a downloaded command-line runtime. It names
        /// the app only if nothing further up does.
        var embedded: String?
        while visited.count <= Self.maximumDepth {
            let pid = child.parentPID
            // Orphans belong to launchd, which says nothing about where they came from.
            guard pid > 1, visited.insert(pid).inserted, let parent = inspector.details(pid) else { break }
            if let start = parent.startTime {
                if let childStart, start > childStart { break }
                childStart = start
            }
            let path = inspector.path(pid)
            if let path, let bundle = AppGrouping.group(forPath: path).bundlePath {
                let name = AppGrouping.group(forPath: path).name
                if bundle.contains("/Library/Application Support/") || bundle.contains(".framework/") {
                    embedded = embedded ?? name
                } else {
                    found.app = name
                    break
                }
            } else {
                search(pid)
            }
            child = parent
        }
        found.app = found.app ?? embedded
        // The pid may have been reused while this was reading it.
        if let sampled = process.startAbsTime, inspector.startAbsTime(process.pid) != sampled { return nil }
        return found
    }
}
