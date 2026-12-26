import Darwin
import Foundation

/// The few file system questions `ProjectFinder` asks.
public protocol ProjectFiles: Sendable {
    /// Whether something is at `path`, without following a symlink there.
    func exists(_ path: String) -> Bool
    /// The start of a regular file's text, or nil when `path` isn't a readable regular file.
    func text(ofFile path: String) -> String?
    /// Whether `path` is on a volume that isn't local, such as a network share.
    func isRemote(_ path: String) -> Bool
}

public struct DiskProjectFiles: ProjectFiles {
    public init() {}

    public func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    public func text(ofFile path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        return count > 0 ? String(decoding: buffer.prefix(count), as: UTF8.self) : nil
    }

    /// Asks only for what the kernel already has, so a share that stopped answering can't hold this up.
    public func isRemote(_ path: String) -> Bool {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        defer { free(mounts) }
        // Without the list any folder could be on a share, so treat it as one and leave it unread.
        guard count > 0, let mounts else { return true }
        return UnsafeBufferPointer(start: mounts, count: Int(count)).contains { mount in
            guard mount.f_flags & UInt32(MNT_LOCAL) == 0 else { return false }
            var name = mount.f_mntonname
            let point = withUnsafeBytes(of: &name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return point != "/" && (path == point || path.hasPrefix(point + "/"))
        }
    }
}

/// A project a process is working in.
public struct Project: Sendable, Equatable {
    /// The repository or project folder, the same for all its worktrees.
    public var key: String
    public var name: String
    /// The worktree's folder name, when it's a linked worktree.
    public var worktree: String?

    public init(key: String, name: String, worktree: String? = nil) {
        self.key = key
        self.name = name
        self.worktree = worktree
    }
}

/// Turns a working directory into a project: the nearest repository, else the nearest folder with a project
/// manifest, else the folder itself. See engineering/decisions/process-origin.md.
public struct ProjectFinder: Sendable {
    public enum Result: Sendable, Equatable {
        case project(Project)
        /// The folder says nothing (a build cache, a temporary folder); whatever started the process may.
        case elsewhere
        /// The home folder or `/`: there's no project.
        case none
    }

    static let manifests = [
        "Package.swift", "Cargo.toml", "package.json", "go.mod", "pyproject.toml", "pom.xml", "build.gradle",
        "build.gradle.kts", "Gemfile",
    ]
    /// Folders inside a project that hold other people's code.
    static let dependencyFolders: Set<String> = ["node_modules", ".build"]
    /// Folder names that say nothing about which project they're in.
    static let genericNames: Set<String> = [
        "src", "lib", "bin", "build", "dist", "target", "out", "test", "tests", "debug", "release",
    ]

    private let home: String
    private let files: any ProjectFiles
    private let ignored: Bucketing

    public init(home: String = NSHomeDirectory(), files: any ProjectFiles = DiskProjectFiles()) {
        self.home = home
        self.files = files
        ignored = Bucketing(home: home)
    }

    public func find(_ directory: String, access: FolderAccess) -> Result {
        let dataless = DatalessFiles.stopMaterializing()
        defer { DatalessFiles.restore(dataless) }
        var parts = Bucketing.normalize(directory).split(separator: "/").map(String.init)
        if let index = parts.firstIndex(where: Self.dependencyFolders.contains) { parts.removeSubrange(index...) }
        let path = "/" + parts.joined(separator: "/")
        if path == "/" || path == home { return .none }
        // Package managers' and toolchains' own folders, and installed software.
        let caches = [".cargo", ".rustup", ".cache", ".npm", "go/pkg", "Library/Caches", "Library/Developer"]
            .map { home + "/" + $0 }
        let installed = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/opt"]
        if (caches + installed).contains(where: { Self.isInside(path, $0) }) { return .elsewhere }

        // Cloud folders, other volumes, network shares and folders that would make macOS ask you for permission are
        // never read. Only a worktree's path says which project it is.
        if ignored.isIgnored(path) || access.wouldPrompt(path) || files.isRemote(path) {
            return worktreeFromPath(parts, path: path)
        }
        // Hidden folders in your home folder and `~/Library` hold tools' own files, some of them repositories
        // (`~/.nvm`, editor extensions). Only a linked worktree there is something you're working on.
        let homeDepth = home.split(separator: "/").count
        let toolFolder =
            Self.isInside(path, home) && (parts[homeDepth].hasPrefix(".") || parts[homeDepth] == "Library")
        var folder = parts
        var manifest: [String]?
        while !folder.isEmpty {
            let candidate = "/" + folder.joined(separator: "/")
            if candidate == home { break }
            if files.exists(candidate + "/.git") {
                let project = repository(folder, path: candidate)
                if !toolFolder || project.worktree != nil { return .project(project) }
                break
            }
            if manifest == nil, Self.manifests.contains(where: { files.exists(candidate + "/" + $0) }) {
                manifest = folder
            }
            folder.removeLast()
        }
        if toolFolder { return worktreeFromPath(parts, path: path) }
        if let manifest {
            return .project(Project(key: "/" + manifest.joined(separator: "/"), name: manifest[manifest.count - 1]))
        }
        if case .project(let project) = worktreeFromPath(parts, path: path) { return .project(project) }
        return unmarked(parts, path: path)
    }

    /// `<project>/…/worktrees/<name>`, readable from the path alone.
    private func worktreeFromPath(_ parts: [String], path: String) -> Result {
        guard let index = parts.firstIndex(of: "worktrees"), let found = WorktreeRollup.location(path),
            found.name.hasSuffix(" worktrees"), found.key != found.container
        else { return .elsewhere }
        return .project(Project(key: found.key, name: String(found.name.dropLast(10)), worktree: parts[index + 1]))
    }

    /// The folder itself, when its name is likely to mean something to you.
    private func unmarked(_ parts: [String], path: String) -> Result {
        let meaningless = ["/private", "/var", "/tmp", "/dev"]
        if meaningless.contains(where: { Self.isInside(path, $0) }) { return .elsewhere }
        // `~/Developer` and the like hold projects, as `/Users` holds home folders.
        let holdsOthers =
            (Self.isInside(path, home) && parts.count == home.split(separator: "/").count + 1)
            || (parts.first == "Users" && parts.count <= 2)
        guard !holdsOthers, let name = parts.last, !name.hasPrefix("."),
            !Self.genericNames.contains(name.lowercased())
        else { return .elsewhere }
        return .project(Project(key: path, name: name))
    }

    /// The project for a folder holding `.git`. A linked worktree has a `.git` file pointing into the main
    /// repository, which names the project.
    private func repository(_ folder: [String], path: String) -> Project {
        let name = folder[folder.count - 1]
        guard let text = files.text(ofFile: path + "/.git"), text.hasPrefix("gitdir:") else {
            return Project(key: path, name: name)
        }
        let target = text.dropFirst("gitdir:".count).prefix { $0 != "\n" }.trimmingCharacters(in: .whitespaces)
        var parts: [String] = []
        for part in ((target.hasPrefix("/") ? "" : path + "/") + target).split(separator: "/") {
            if part == ".." { _ = parts.popLast() } else if part != "." { parts.append(String(part)) }
        }
        // `<main>/.git/worktrees/<id>`, or `<name>.git/worktrees/<id>` for a bare repository. Submodules point into
        // `.git/modules` and are projects of their own.
        guard parts.count >= 3, parts[parts.count - 2] == "worktrees" else { return Project(key: path, name: name) }
        var main = Array(parts.dropLast(2))
        if main.last == ".git" || main.last == ".bare" { main.removeLast() }
        guard var project = main.last else { return Project(key: path, name: name) }
        if project.hasSuffix(".git") { project.removeLast(4) }
        return Project(key: "/" + main.joined(separator: "/"), name: project, worktree: name)
    }

    private static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder + "/")
    }
}
