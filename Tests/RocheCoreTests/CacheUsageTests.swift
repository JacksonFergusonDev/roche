import Foundation
import Testing

@testable import RocheCore

@Suite struct CacheUsageTests {
    let home = "/Users/test"
    var catalog: CacheCatalog { CacheCatalog(access: FolderAccess(home: home, fullDiskAccess: false)) }

    @Test func showsLatestSizesEvenWithoutGrowthAndSkipsMissingOrStaleFolders() {
        let now: TimeInterval = 100_000
        let uv = home + "/Library/Caches/uv"
        let brew = home + "/Library/Caches/Homebrew"
        let builds = home + "/.cargo/registry"
        let prek = home + "/.cache/prek"
        let npm = home + "/.npm"
        let reports = CacheUsage.report(
            sizes: [
                BucketSize(time: now - 900, path: uv, bytes: 70, status: .ok),
                BucketSize(time: now - 600, path: uv, bytes: 90, status: .ok),
                BucketSize(time: now - 4000, path: brew, bytes: 200, status: .ok),
                BucketSize(time: now - 600, path: builds, bytes: 85, status: .ok),
                BucketSize(time: now - 500, path: builds, bytes: 80, status: .unreadable),
                BucketSize(time: now - 900, path: prek, bytes: 20, status: .ok),
                BucketSize(time: now - 100, path: prek, bytes: 0, status: .missing),
                BucketSize(time: now - 91_000, path: npm, bytes: 300, status: .ok),
            ], window: 3600, now: now, catalog: catalog)
        #expect(reports.map(\.size.path) == [brew, uv, builds])
        #expect(reports.map(\.change) == [nil, 20, nil])
        #expect(reports.last?.size.status == .unreadable)
    }

    @Test func aCacheCreatedInTheWindowGrewFromZero() {
        let now: TimeInterval = 100_000
        let uv = home + "/Library/Caches/uv"
        let npm = home + "/.npm"
        let reports = CacheUsage.report(
            sizes: [
                BucketSize(time: now - 600, path: uv, bytes: 90, status: .ok, created: now - 900),
                BucketSize(time: now - 600, path: npm, bytes: 80, status: .ok, created: now - 7200),
            ], window: 3600, now: now, catalog: catalog)
        #expect(reports.map(\.size.path) == [uv, npm])
        #expect(reports.map(\.change) == [90, nil])
    }

    @Test func containerCommandsSelectTheBuilderAndPreserveItsConfirmation() throws {
        for (entry, context) in [(CacheCatalog.orbStack, "orbstack"), (CacheCatalog.dockerDesktop, "desktop-linux")] {
            let path = BucketNaming.expand(entry, home: home)
            let guidance = try #require(catalog.guidance(for: path))
            #expect(guidance.preview == "docker --context \(context) system df")
            #expect(
                guidance.cleanup == "docker --context \(context) buildx prune --builder \(context) --filter until=168h")
        }
        #expect(catalog.guidance(for: home + "/.orbstack") == nil)
        #expect(catalog.guidance(for: home + "/OrbStack") == nil)
    }

    @Test func cargoRequiresAnActualTaggedTargetAndQuotesTheWorktreePath() throws {
        let temp = try TemporaryDirectory()
        let home = temp.url.path
        let worktree = home + "/project/.worktrees/Jackson's branch"
        let target = worktree + "/target"
        let catalog = CacheCatalog(access: FolderAccess(home: home, fullDiskAccess: false))
        let bucketing = Bucketing(home: home)
        let event = target + "/debug/deps"
        let fallback = home + "/project/.worktrees"
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: worktree + "/Cargo.toml"))
        #expect(bucketing.bucket(for: event, isCargoTarget: catalog.isCargoTarget) == fallback)
        #expect(catalog.guidance(for: target) == nil)

        try Data().write(to: URL(fileURLWithPath: target + "/CACHEDIR.TAG"))
        #expect(bucketing.bucket(for: event, isCargoTarget: catalog.isCargoTarget) == target)
        let guidance = try #require(catalog.guidance(for: target))
        #expect(guidance.preview == (guidance.cleanup ?? "") + " --dry-run")
        #expect(guidance.cleanup?.contains("Jackson'\\''s branch/target'") == true)
        #expect(guidance.cleanup?.hasPrefix("CARGO_BUILD_BUILD_DIR=") == true)
        #expect(catalog.guidance(for: target + "/debug") == nil)

        let guardedProject = home + "/Documents/project"
        let guardedTarget = guardedProject + "/target"
        try FileManager.default.createDirectory(atPath: guardedTarget, withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: guardedProject + "/Cargo.toml"))
        try Data().write(to: URL(fileURLWithPath: guardedTarget + "/CACHEDIR.TAG"))
        #expect(!catalog.isCargoTarget(guardedTarget))
        let allowed = CacheCatalog(access: FolderAccess(home: home, fullDiskAccess: true))
        #expect(allowed.isCargoTarget(guardedTarget))

        let symlinkProject = home + "/symlink"
        try FileManager.default.createDirectory(atPath: symlinkProject, withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: symlinkProject + "/Cargo.toml"))
        let symlinkTarget = symlinkProject + "/target"
        try FileManager.default.createSymbolicLink(atPath: symlinkTarget, withDestinationPath: target)
        #expect(!catalog.isCargoTarget(symlinkTarget))
    }

    @Test func upgradesTheStockWatchlistAndKeepsCustomSettings() throws {
        var settings = RocheSettings()
        settings.watchlist = RocheSettings.previousDefaultWatchlist
        let old = try JSONEncoder().encode(settings)
        #expect(RocheSettings.decode(old).watchlist == RocheSettings.defaultWatchlist)
        settings.watchlist = ["~/Developer/example/target"]
        let custom = try JSONEncoder().encode(settings)
        #expect(RocheSettings.decode(custom).watchlist == settings.watchlist)
    }
}
