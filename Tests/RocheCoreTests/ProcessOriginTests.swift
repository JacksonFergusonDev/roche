import Foundation
import Synchronization
import Testing

@testable import RocheCore

private let home = "/Users/x"
private let compiler = "/usr/local/bin/compiler"
private let shell = "/bin/zsh"
private let terminal = "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"

/// A process table that can be changed between calls.
private final class FakeInspector: ProcessInspector {
    struct Entry: Sendable {
        var parent: Int32
        var path: String
        var start: UInt64?
        var directory: String?
        var absTime: UInt64 = 1
    }

    private let table: Mutex<[Int32: Entry]>
    private let reads = Mutex(0)

    init(_ entries: [Int32: Entry]) { table = Mutex(entries) }

    var detailReads: Int { reads.withLock { $0 } }
    func set(_ pid: Int32, _ entry: Entry?) { table.withLock { $0[pid] = entry } }

    func details(_ pid: Int32) -> ProcessDetails? {
        reads.withLock { $0 += 1 }
        return table.withLock { $0[pid] }.map { ProcessDetails(parentPID: $0.parent, startTime: $0.start) }
    }
    func path(_ pid: Int32) -> String? { table.withLock { $0[pid]?.path } }
    func workingDirectory(_ pid: Int32) -> String? { table.withLock { $0[pid]?.directory } }
    func startAbsTime(_ pid: Int32) -> UInt64? { table.withLock { $0[pid]?.absTime } }
}

/// A file system of marker paths and `.git` files that remembers what it was asked.
private final class FakeFiles: ProjectFiles {
    private let paths: Set<String>
    private let texts: [String: String]
    private let remote: [String]
    private let log = Mutex<[String]>([])

    init(_ paths: Set<String> = [], texts: [String: String] = [:], remote: [String] = []) {
        self.paths = paths.union(texts.keys)
        self.texts = texts
        self.remote = remote
    }

    var asked: [String] { log.withLock { $0 } }
    func exists(_ path: String) -> Bool {
        log.withLock { $0.append(path) }
        return paths.contains(path)
    }
    func text(ofFile path: String) -> String? {
        log.withLock { $0.append(path) }
        return texts[path]
    }
    func isRemote(_ path: String) -> Bool { remote.contains { path.hasPrefix($0) } }
}

private func entry(
    _ parent: Int32, _ path: String, start: UInt64? = 100, in directory: String? = "/"
) -> FakeInspector.Entry {
    FakeInspector.Entry(parent: parent, path: path, start: start, directory: directory)
}

private func process(_ pid: Int32, _ bytes: UInt64 = 100, path: String = compiler) -> ProcessRecord {
    ProcessRecord(pid: pid, path: path, footprintBytes: bytes, startAbsTime: 1)
}

private func origin(
    _ inspector: FakeInspector, _ processes: [ProcessRecord], files: FakeFiles = FakeFiles(),
    fullDiskAccess: Bool = false
) -> ProcessOrigin? {
    var resolver = OriginResolver(inspector: inspector, files: files, home: home)
    let groups = AppGrouping.topGroups(processes)
    return resolver.origins(for: groups, processes: processes, fullDiskAccess: fullDiskAccess)["compiler"]
}

private let repo = "/Users/x/code/my-app"
private let repoFiles = FakeFiles([repo + "/.git"])

@Suite struct OriginAncestryTests {
    /// Terminal (400) → login, which runs as root (300) → zsh (200) → compiler (100).
    fileprivate func terminalSession(directory: String = repo) -> FakeInspector {
        FakeInspector([
            100: entry(200, compiler, start: 30, in: directory),
            200: entry(300, shell, start: 20, in: directory),
            300: entry(400, "/usr/bin/login", start: nil, in: nil),
            400: entry(1, terminal, start: 10),
        ])
    }

    @Test func walksThroughShellsAndLoginToTheApp() {
        let found = origin(terminalSession(), [process(100)], files: repoFiles)
        #expect(found == ProcessOrigin(app: "Terminal", project: "my-app"))
        #expect(found?.summary == "my-app, started from Terminal")
    }

    @Test func orphansSayNothingAboutTheApp() {
        let inspector = FakeInspector([
            100: entry(200, compiler, in: repo), 200: entry(1, "/opt/homebrew/bin/tmux", in: repo),
        ])
        #expect(origin(inspector, [process(100)], files: repoFiles) == ProcessOrigin(project: "my-app"))
    }

    @Test func aParentThatStartedLaterHasTakenOverAnExitedOnesPID() {
        let inspector = terminalSession()
        inspector.set(400, entry(1, terminal, start: 25))  // after the shell below login
        #expect(origin(inspector, [process(100)], files: repoFiles) == ProcessOrigin(project: "my-app"))
    }

    @Test func aSampledProcessThatExitedOrWasReplacedIsLeftOut() {
        let inspector = terminalSession()
        #expect(origin(inspector, [process(999)]) == nil)
        var replaced = entry(200, compiler, start: 40, in: repo)
        replaced.absTime = 2
        inspector.set(100, replaced)
        #expect(origin(inspector, [process(100)], files: repoFiles) == nil)
        inspector.set(100, entry(200, "/usr/bin/other", in: repo))
        #expect(origin(inspector, [process(100)], files: repoFiles) == nil)
    }

    @Test func loopsAndLongChainsEnd() {
        let loop = FakeInspector([100: entry(200, compiler), 200: entry(100, shell)])
        #expect(origin(loop, [process(100)]) == nil)
        #expect(loop.detailReads == 2)
        let chain = FakeInspector(
            Dictionary(uniqueKeysWithValues: (100...300).map { (Int32($0), entry(Int32($0) + 1, compiler)) }))
        #expect(origin(chain, [process(100)]) == nil)
        #expect(chain.detailReads <= OriginResolver.maximumDepth + 1)
    }

    @Test func unreadableProcessesLeaveTheirPartOut() {
        let inspector = terminalSession()
        inspector.set(100, entry(200, compiler, start: 30, in: nil))
        #expect(origin(inspector, [process(100)], files: repoFiles) == ProcessOrigin(app: "Terminal"))
    }

    @Test func theRootAndHomeFoldersAreNoProject() {
        for directory in ["/", home] {
            let inspector = terminalSession()
            inspector.set(100, entry(200, compiler, start: 30, in: directory))
            // Not the shell's folder either: the process has its own.
            #expect(origin(inspector, [process(100)], files: repoFiles) == ProcessOrigin(app: "Terminal"))
        }
    }

    @Test func aBuildCacheFolderLooksToWhatStartedIt() {
        let inspector = terminalSession()
        inspector.set(100, entry(200, compiler, start: 30, in: home + "/.cargo/registry/src/index/dep-1.0.0"))
        #expect(
            origin(inspector, [process(100)], files: repoFiles)
                == ProcessOrigin(app: "Terminal", project: "my-app"))
    }

    @Test func aRuntimeBundledInsideAnAppsFilesYieldsToTheAppAboveIt() {
        let runtime = home + "/Library/Application Support/Desk/cli/1.0/agent.app/Contents/MacOS/agent"
        let inspector = FakeInspector([
            100: entry(200, compiler), 200: entry(300, runtime),
            300: entry(1, "/Applications/Desk.app/Contents/MacOS/Desk"),
        ])
        #expect(origin(inspector, [process(100)]) == ProcessOrigin(app: "Desk"))
        inspector.set(200, entry(1, runtime))
        #expect(origin(inspector, [process(100)]) == ProcessOrigin(app: "agent"))
    }

    private let developer = "/Applications/Xcode.app/Contents/Developer"

    private var bundledTools: [String] {
        [
            developer + "/usr/bin/make",
            developer + "/usr/bin/swift-test",
            developer + "/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
            developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-build",
            "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
            "/Applications/Editor.app/Contents/Resources/app/bin/tool",
            "/Applications/Editor.app/Contents/MacOS/xbin/tool",
        ]
    }

    @Test func toolsShippedInsideABundleAreNotTheApp() {
        for tool in bundledTools {
            let inspector = FakeInspector([
                100: entry(200, compiler, start: 30, in: repo), 200: entry(300, tool, start: 20, in: repo),
                300: entry(400, shell, start: 15, in: repo), 400: entry(1, terminal, start: 10),
            ])
            #expect(
                origin(inspector, [process(100)], files: repoFiles)?.summary == "my-app, started from Terminal",
                "\(tool)")
            // Under a detached tmux server there is no app to name.
            inspector.set(300, entry(1, "/opt/homebrew/bin/tmux", start: 15, in: repo))
            #expect(origin(inspector, [process(100)], files: repoFiles)?.summary == "my-app", "\(tool)")
        }
    }

    @Test func anXcodeBuildIsStartedFromXcode() {
        let service =
            "/Applications/Xcode.app/Contents/SharedFrameworks/SwiftBuild.framework/Versions/A/PlugIns/SWBBuildService.bundle/Contents/MacOS/SWBBuildService"
        let inspector = FakeInspector([
            100: entry(200, compiler), 200: entry(300, service),
            300: entry(1, "/Applications/Xcode.app/Contents/MacOS/Xcode"),
        ])
        #expect(origin(inspector, [process(100)]) == ProcessOrigin(app: "Xcode"))
    }

    @Test func anAppsMainProgramAndItsHelperAppsNameTheApp() {
        let helper =
            "/Applications/Editor.app/Contents/Frameworks/Editor Helper.app/Contents/MacOS/Editor Helper"
        #expect(OriginResolver.appName(ofExecutable: helper) == "Editor")
        #expect(OriginResolver.appName(ofExecutable: terminal) == "Terminal")
        for tool in bundledTools { #expect(OriginResolver.appName(ofExecutable: tool) == nil, "\(tool)") }
    }

    @Test func appGroupsAreNotResolved() {
        let inspector = terminalSession()
        var resolver = OriginResolver(inspector: inspector, files: repoFiles, home: home)
        let processes = [process(400, path: terminal)]
        let found = resolver.origins(
            for: AppGrouping.topGroups(processes), processes: processes, fullDiskAccess: false)
        #expect(found.isEmpty)
        #expect(inspector.detailReads == 0)
    }

    @Test func aProcessIsNotReadAgainForAWhile() {
        let inspector = terminalSession()
        var resolver = OriginResolver(inspector: inspector, files: repoFiles, home: home)
        let processes = [process(100)]
        let groups = AppGrouping.topGroups(processes)
        _ = resolver.origins(for: groups, processes: processes, fullDiskAccess: false, now: 0)
        let first = inspector.detailReads
        _ = resolver.origins(for: groups, processes: processes, fullDiskAccess: false, now: 30)
        let again = inspector.detailReads
        #expect(again == first)
        _ = resolver.origins(for: groups, processes: processes, fullDiskAccess: true, now: 31)
        let afterAccess = inspector.detailReads
        #expect(afterAccess == first * 2)
    }

    @Test func aChangeOfFolderIsSeenAfterAMinuteAndTheAppIsKept() {
        let inspector = terminalSession()
        let files = FakeFiles([repo + "/.git", "/Users/x/code/other/.git"])
        var resolver = OriginResolver(inspector: inspector, files: files, home: home)
        let processes = [process(100)]
        let groups = AppGrouping.topGroups(processes)
        func read(at now: TimeInterval) -> String? {
            resolver.origins(for: groups, processes: processes, fullDiskAccess: false, now: now)["compiler"]?.summary
        }
        let before = read(at: 0)
        #expect(before == "my-app, started from Terminal")
        let asked = files.asked.count
        let unchanged = read(at: 60)
        #expect(unchanged == before)
        #expect(files.asked.count == asked)
        inspector.set(100, entry(200, compiler, start: 30, in: "/Users/x/code/other"))
        // The terminal has quit since, orphaning the shell.
        inspector.set(200, entry(1, shell, start: 20, in: repo))
        let soon = read(at: 90)
        #expect(soon == before)
        let later = read(at: 120)
        #expect(later == "other, started from Terminal")
    }

    @Test func aMissingPartIsLookedForAgain() {
        let inspector = terminalSession(directory: "/")
        inspector.set(400, entry(1, "/usr/bin/not-an-app", start: 10))
        var resolver = OriginResolver(inspector: inspector, files: repoFiles, home: home)
        let processes = [process(100)]
        let groups = AppGrouping.topGroups(processes)
        let none = resolver.origins(for: groups, processes: processes, fullDiskAccess: false, now: 0)
        #expect(none.isEmpty)
        inspector.set(100, entry(200, compiler, start: 30, in: repo))
        inspector.set(400, entry(1, terminal, start: 10))
        let found = resolver.origins(for: groups, processes: processes, fullDiskAccess: false, now: 60)
        #expect(found["compiler"]?.summary == "my-app, started from Terminal")
    }

    @Test func namesAreMadeFitToShow() {
        #expect(OriginResolver.cleaned("a\u{1B}[31m\u{202E}b\nc\u{2028}d") == "a[31mbcd")
        #expect(OriginResolver.cleaned("  my \u{A0}  app ") == "my app")
        #expect(OriginResolver.cleaned("\u{7}\u{200F}") == nil)
        #expect(OriginResolver.cleaned(String(repeating: "a", count: 100))?.count == OriginResolver.longestName)
        let stacked = "e" + String(repeating: "\u{301}", count: 500)
        #expect((OriginResolver.cleaned(stacked)?.unicodeScalars.count ?? 0) <= 2 * OriginResolver.longestName)

        let inspector = terminalSession(directory: "/Users/x/code/\u{1B}\u{202E}")
        inspector.set(400, entry(1, "/Applications/Bad\u{202E}.app/Contents/MacOS/Bad", start: 10))
        let files = FakeFiles(["/Users/x/code/\u{1B}\u{202E}/.git"])
        #expect(origin(inspector, [process(100)], files: files) == ProcessOrigin(app: "Bad"))
    }
}

@Suite struct OriginSpreadTests {
    private let files = FakeFiles(["/Users/x/a/.git", "/Users/x/b/.git", "/Users/x/c/.git"])

    /// One compiler per (folder, bytes), each started from Terminal.
    private func resolve(_ work: [(String, UInt64)], files: FakeFiles? = nil) -> ProcessOrigin? {
        var table: [Int32: FakeInspector.Entry] = [1000: entry(1, terminal, start: 1)]
        var processes: [ProcessRecord] = []
        for (index, (folder, bytes)) in work.enumerated() {
            let pid = Int32(index + 100)
            table[pid] = entry(1000, compiler, in: folder)
            processes.append(process(pid, bytes))
        }
        return origin(FakeInspector(table), processes, files: files ?? self.files)
    }

    @Test func oneProjectHoldingNearlyAllIsNamed() {
        let found = resolve([("/Users/x/a", 90), ("/Users/x/b", 10)])
        #expect(found?.summary == "a, started from Terminal")
    }

    @Test func oneHoldingMostSaysMostly() {
        let found = resolve([("/Users/x/a", 60), ("/Users/x/b", 40)])
        #expect(found?.summary == "mostly a, started from Terminal")
    }

    @Test func noneHoldingHalfSaysHowManyThereAre() {
        let found = resolve([("/Users/x/a", 40), ("/Users/x/b", 30), ("/Users/x/c", 30)])
        #expect(found?.summary == "spread over 3 projects, started from Terminal")
    }

    @Test func aMostlyUnknownGroupNamesNoProject() {
        let found = resolve([("/", 80), ("/Users/x/a", 10), ("/Users/x/b", 10)])
        #expect(found?.summary == "started from Terminal")
    }

    @Test func worktreesOfOneProjectAddUp() {
        let worktrees = FakeFiles(texts: [
            "/Users/x/a/.claude/worktrees/one/.git": "gitdir: /Users/x/a/.git/worktrees/one\n",
            "/Users/x/a/.claude/worktrees/two/.git": "gitdir: /Users/x/a/.git/worktrees/two\n",
        ])
        let both = resolve(
            [("/Users/x/a/.claude/worktrees/one", 50), ("/Users/x/a/.claude/worktrees/two", 50)], files: worktrees)
        #expect(both?.project == "a worktrees")
        let one = resolve([("/Users/x/a/.claude/worktrees/one/src", 100)], files: worktrees)
        #expect(one?.project == "a worktree one")
    }
}

@Suite struct ProjectFinderTests {
    private func find(
        _ directory: String, _ files: FakeFiles, fullDiskAccess: Bool = false
    ) -> ProjectFinder.Result {
        ProjectFinder(home: home, files: files)
            .find(directory, access: FolderAccess(home: home, fullDiskAccess: fullDiskAccess))
    }

    private func project(_ key: String, _ name: String, worktree: String? = nil) -> ProjectFinder.Result {
        .project(Project(key: key, name: name, worktree: worktree))
    }

    @Test func theRepositoryWinsOverAPackageInsideIt() {
        let files = FakeFiles([repo + "/.git", repo + "/crates/core/Cargo.toml"])
        #expect(find(repo + "/crates/core/src", files) == project(repo, "my-app"))
    }

    @Test func aManifestMarksAProjectWithoutARepository() {
        let files = FakeFiles(["/Users/x/code/tool/package.json"])
        #expect(find("/Users/x/code/tool/src/lib", files) == project("/Users/x/code/tool", "tool"))
    }

    @Test func toolInstallsAreNotProjects() {
        let files = FakeFiles([
            home + "/.nvm/.git", home + "/.vscode/extensions/ext-1.0/package.json",
            home + "/Library/pnpm/global/package.json",
        ])
        for path in [
            home + "/.nvm", home + "/.vscode/extensions/ext-1.0",
            home + "/.local/share/mise/installs/node/22/lib/node_modules/pkg", home + "/Library/pnpm/global",
        ] {
            #expect(find(path, files) == .elsewhere, "\(path)")
        }
    }

    @Test func aLinkedWorktreeInAHiddenFolderIsAProject() {
        let files = FakeFiles(texts: [
            home + "/.tool/worktrees/ab12/.git": "gitdir: /Users/x/code/my-app/.git/worktrees/ab12\n"
        ])
        #expect(find(home + "/.tool/worktrees/ab12", files) == project(repo, "my-app", worktree: "ab12"))
    }

    @Test func genericFoldersAreNotProjects() {
        for path in [
            "/Users", "/Users/other", home + "/Developer", home + "/anything", home + "/code/x/src",
            home + "/code/x/Build", home + "/code/x/dist", home + "/code/x/release",
        ] {
            #expect(find(path, FakeFiles()) == .elsewhere, "\(path)")
        }
        // Marked, they are.
        let files = FakeFiles([home + "/Developer/.git"])
        #expect(find(home + "/Developer", files) == project(home + "/Developer", "Developer"))
    }

    @Test func otherwiseTheFolderItselfIsTheProject() {
        #expect(find("/Users/x/code/scripts", FakeFiles()) == project("/Users/x/code/scripts", "scripts"))
    }

    @Test func aHomeFolderRepositoryIsNotAProject() {
        let files = FakeFiles([home + "/.git"])
        #expect(find("/Users/x/code/notes", files) == project("/Users/x/code/notes", "notes"))
    }

    @Test func dependenciesBelongToTheProjectHoldingThem() {
        let files = FakeFiles([repo + "/.git", repo + "/node_modules/dep/package.json"])
        #expect(find(repo + "/node_modules/dep", files) == project(repo, "my-app"))
        #expect(find(repo + "/.build/checkouts/dep", files) == project(repo, "my-app"))
    }

    @Test func worktreesNameTheMainProjectAndThemselves() {
        let files = FakeFiles(texts: [
            "/Users/x/wt/fix-login/.git": "gitdir: /Users/x/code/my-app/.git/worktrees/fix-login3\n",
            "/Users/x/code/rel/.git": "gitdir: ../my-app/.git/worktrees/rel\n",
            "/Users/x/bare/feature/.git": "gitdir: /Users/x/bare/tool.git/worktrees/feature\n",
            "/Users/x/code/my-app/vendor/sub/.git": "gitdir: ../../.git/modules/sub\n",
        ])
        #expect(find("/Users/x/wt/fix-login", files) == project(repo, "my-app", worktree: "fix-login"))
        #expect(find("/Users/x/code/rel", files) == project(repo, "my-app", worktree: "rel"))
        #expect(
            find("/Users/x/bare/feature", files)
                == project("/Users/x/bare/tool.git", "tool", worktree: "feature"))
        #expect(find(repo + "/vendor/sub", files) == project(repo + "/vendor/sub", "sub"))
    }

    @Test func unmarkedSystemAndTemporaryFoldersSayNothing() {
        for path in [
            "/private/var/folders/ab/T/x", "/private/tmp/build", "/opt/homebrew/lib", "/usr/local/x",
            home + "/Library/Developer/Xcode/DerivedData/app", home + "/.config", home + "/.cache/uv/x",
        ] {
            #expect(find(path, FakeFiles()) == .elsewhere, "\(path)")
        }
        #expect(find("/", FakeFiles()) == .none)
        #expect(find(home + "/", FakeFiles()) == .none)
    }

    @Test func aMarkedTemporaryFolderIsAProject() {
        let files = FakeFiles(["/private/tmp/job/.git"])
        #expect(find("/private/tmp/job", files) == project("/private/tmp/job", "job"))
    }

    @Test func guardedFoldersAreNotReadWithoutFullDiskAccess() {
        for folder in ["Desktop", "Documents", "Downloads", "Library/Containers", "Library/Group Containers"] {
            let files = FakeFiles([home + "/\(folder)/.git"])
            _ = find(home + "/\(folder)/a/b", files)
            #expect(files.asked.isEmpty, "\(folder)")
        }
        let files = FakeFiles([home + "/Documents/a/.git"])
        #expect(find(home + "/Documents/a/b", files) == .elsewhere)
        #expect(
            find(home + "/Documents/a/b", files, fullDiskAccess: true) == project(home + "/Documents/a", "a"))
        #expect(
            find(home + "/Documents/a/.claude/worktrees/w", FakeFiles())
                == project(home + "/Documents/a", "a", worktree: "w"))
    }

    @Test func cloudFoldersOtherVolumesAndSharesAreNotRead() {
        let files = FakeFiles(remote: ["/Users/x/share"])
        for path in [home + "/Library/CloudStorage/Drive/a", "/Volumes/Disk/a", "/Users/x/share/a"] {
            _ = find(path, files, fullDiskAccess: true)
        }
        #expect(files.asked.isEmpty)
        #expect(find("/Volumes/Disk/a", files) == .elsewhere)
        #expect(
            find("/Volumes/Disk/a/worktrees/w", files)
                == project("/Volumes/Disk/a", "a", worktree: "w"))
    }
}

@Suite struct LiveOriginTests {
    @Test func resolvesAChildProcessInAProjectFolder() throws {
        let directory = try TemporaryDirectory()
        let project = directory.url.appendingPathComponent("live-project", isDirectory: true)
        let inside = project.appendingPathComponent("src", isDirectory: true)
        for folder in [project.appendingPathComponent(".git"), inside] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        child.currentDirectoryURL = inside
        try child.run()
        defer {
            child.terminate()
            child.waitUntilExit()
        }

        let processes = DarwinProcessSampler().read().processes.filter { $0.pid == child.processIdentifier }
        try #require(processes.count == 1)
        var resolver = OriginResolver()
        let found = resolver.origins(
            for: AppGrouping.topGroups(processes), processes: processes, fullDiskAccess: false)
        #expect(found["sleep"]?.project == "live-project")

        let inspector = DarwinProcessInspector()
        let details = try #require(inspector.details(child.processIdentifier))
        #expect(details.parentPID == getpid())
        #expect(details.startTime != nil)
        // Another user's process still says what started it.
        #expect(inspector.details(1) != nil)
    }
}
