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
    /// How long before a process's folder and any missing part are read again.
    static let refreshAfter: TimeInterval = 55

    private struct Key: Hashable {
        var pid: Int32
        var start: UInt64?
    }

    private struct Found {
        var app: String?
        var project: Project?
        /// What each folder read on the way said, so it is only looked into again when a process changes folder.
        var folders: [String: ProjectFinder.Result] = [:]
        var readAt: TimeInterval = 0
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
        for groups: [AppGroup], processes: [ProcessRecord], fullDiskAccess: Bool,
        now: TimeInterval = Date().timeIntervalSince1970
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
        return members.compactMapValues { origin(of: $0, now: now) }
    }

    private mutating func origin(of members: [ProcessRecord], now: TimeInterval) -> ProcessOrigin? {
        let total = Double(members.reduce(0) { $0 + $1.footprintBytes })
        guard total > 0 else { return nil }
        var apps: [String: Double] = [:]
        var projects: [String: Double] = [:]
        var worktrees: [String: [String?: Double]] = [:]
        var names: [String: String] = [:]
        let largest = members.sorted { ($0.footprintBytes, $1.pid) > ($1.footprintBytes, $0.pid) }
        for process in largest.prefix(Self.maximumProcesses) {
            guard let found = found(for: process, now: now) else { continue }
            let share = Double(process.footprintBytes) / total
            if let app = found.app.flatMap(Self.cleaned) { apps[app, default: 0] += share }
            if let project = found.project, let name = Self.cleaned(project.name) {
                projects[project.key, default: 0] += share
                let worktree = project.worktree.flatMap(Self.cleaned)
                worktrees[project.key, default: [:]][worktree, default: 0] += share
                names[project.key] = name
            }
        }

        var origin = ProcessOrigin()
        if let app = apps.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), app.value >= 0.5 {
            origin.app = app.key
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
        guard let top = worktrees.max(by: { $0.value < $1.value }) else { return name }
        if top.value >= share * Self.nearlyAll {
            return top.key.map { "\(name) worktree \($0)" } ?? name
        }
        return "\(name) worktrees"
    }

    /// A folder, worktree or app name made fit for a notification or the terminal: no control or formatting
    /// characters (escape codes, right-to-left overrides, line breaks) and not too long. Nil when nothing is left.
    static func cleaned(_ name: String) -> String? {
        let visible = name.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
        var text = String(String.UnicodeScalarView(visible)).split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        if text.count > longestName {
            text = text.prefix(longestName / 2) + "…" + text.suffix(longestName / 2 - 1)
        }
        // One character can be any number of scalars, such as a letter under a pile of accents.
        if text.unicodeScalars.count > 2 * longestName {
            text = String(String.UnicodeScalarView(text.unicodeScalars.prefix(2 * longestName - 1))) + "…"
        }
        return text.isEmpty ? nil : text
    }

    /// The name of the app an executable is the main program of: it sits directly in `<name>.app/Contents/MacOS`.
    /// Tools shipped inside a bundle (`make` and `python3` in Xcode, a `Python.app` in a framework) aren't the app
    /// that started anything.
    static func appName(ofExecutable path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count >= 4, parts[parts.count - 2] == "MacOS", parts[parts.count - 3] == "Contents",
            parts[parts.count - 4].hasSuffix(".app")
        else { return nil }
        let outer = parts.dropLast(4)
        guard !outer.contains(where: { $0.hasSuffix(".framework") }),
            !zip(outer, outer.dropFirst()).contains(where: {
                $0 == "Contents" && ($1 == "Developer" || $1 == "Resources")
            })
        else { return nil }
        return AppGrouping.group(forPath: path).name
    }

    private mutating func found(for process: ProcessRecord, now: TimeInterval) -> Found? {
        let key = Key(pid: process.pid, start: process.startAbsTime)
        let cached = cache[key]
        // Either direction, so a clock set back doesn't freeze what was found.
        if let cached, abs(now - cached.readAt) < Self.refreshAfter { return cached }
        guard var found = walk(from: process, previous: cached) else { return nil }
        // Where a process was started from doesn't change, even if that app has since quit.
        found.app = cached?.app ?? found.app
        found.readAt = now
        cache[key] = found
        return found
    }

    /// Nil when the process that was sampled has exited, including when its pid now belongs to another one.
    private func walk(from process: ProcessRecord, previous: Found?) -> Found? {
        guard var child = inspector.details(process.pid), inspector.path(process.pid) == process.path else {
            return nil
        }
        var found = Found()
        let access = FolderAccess(home: home, fullDiskAccess: fullDiskAccess)
        var searching = true
        func search(_ pid: Int32) {
            guard searching else { return }
            var result = ProjectFinder.Result.none
            if let directory = inspector.workingDirectory(pid) {
                result = previous?.folders[directory] ?? finder.find(directory, access: access)
                found.folders[directory] = result
            }
            switch result {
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
            if let path = inspector.path(pid), let name = Self.appName(ofExecutable: path) {
                if path.contains("/Library/Application Support/") {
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
