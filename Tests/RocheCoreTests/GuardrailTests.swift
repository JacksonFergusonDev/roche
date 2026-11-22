import Foundation
import Testing

@testable import RocheCore

@Suite struct FolderAccessTests {
    @Test func withoutFullDiskAccessPromptingFoldersAreOffLimits() {
        let access = FolderAccess(home: "/Users/x", fullDiskAccess: false)
        #expect(access.wouldPrompt("/Users/x/Downloads"))
        #expect(access.wouldPrompt("/Users/x/Library/Containers/com.docker.docker"))
        #expect(access.wouldPrompt("/Users/x/Library/Group Containers/group.a/b"))
        #expect(!access.wouldPrompt("/Users/x/Library/Caches"))
        #expect(!access.wouldPrompt("/Users/x/DownloadsOld"))
        #expect(access.skipped.contains("/Users/x/Documents"))
    }

    @Test func fullDiskAccessOpensEverything() {
        let access = FolderAccess(home: "/Users/x", fullDiskAccess: true)
        #expect(!access.wouldPrompt("/Users/x/Downloads"))
        #expect(access.skipped.isEmpty)
    }

    @Test func probeSucceedsWhenAnyPrivacyDatabaseOpens() throws {
        let dir = try TemporaryDirectory()
        let system = dir.url.path + "/system/TCC.db"
        let user = dir.url.path + "/user/TCC.db"
        #expect(!FolderAccess.probeFullDiskAccess(candidates: [system, user]))

        // Recent macOS versions have only the system database.
        try FileManager.default.createDirectory(atPath: dir.url.path + "/system", withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: system))
        #expect(FolderAccess.probeFullDiskAccess(candidates: [system, user]))
        #expect(FolderAccess.probeFullDiskAccess(candidates: [user, system]))
    }

    @Test func probeChecksTheSystemDatabaseFirst() {
        let files = FolderAccess.probeFiles(home: "/Users/x")
        #expect(files.first == "/Library/Application Support/com.apple.TCC/TCC.db")
        #expect(files.contains("/Users/x/Library/Application Support/com.apple.TCC/TCC.db"))
    }
}

@Suite struct GuardrailTests {
    @Test func settingsArePulledIntoSafeRanges() {
        var settings = RocheSettings()
        settings.thrashing.swapRate = 0
        settings.thrashing.window = .nan
        settings.disk.forecastHorizon = 3600
        settings.disk.urgentHorizon = 7200
        settings.snoozeDuration = 10 * 86_400
        let clean = settings.sanitized()
        #expect(clean.thrashing.swapRate == 1024 * 1024)
        #expect(clean.thrashing.window == RocheSettings().thrashing.window)
        #expect(clean.disk.urgentHorizon == 3600)
        #expect(clean.snoozeDuration == 24 * 3600)
        #expect(RocheSettings().sanitized() == RocheSettings())
    }

    @Test func watchlistKeepsOnlySensibleFolders() {
        var settings = RocheSettings()
        settings.watchlist = ["~/Downloads", "Downloads", "/", "~", "~/", " ~/Downloads ", "brew:cache", "/opt/x/"]
        #expect(settings.sanitized().watchlist == ["~/Downloads", "brew:cache", "/opt/x/"])
        #expect(RocheSettings.isValidWatchlistEntry("~/Projects"))
        #expect(!RocheSettings.isValidWatchlistEntry("Projects"))
        #expect(!RocheSettings.isValidWatchlistEntry("/System/Volumes/Data"))
    }

    @Test func notificationsStopAtTheHourlyCeiling() {
        var budget = NotificationBudget()
        let first = (0..<6).map { budget.allow(at: Double($0) * 60) }
        #expect(first == Array(repeating: true, count: 6))
        let seventh = budget.allow(at: 600)
        #expect(!seventh)
        let nextHour = budget.allow(at: 3601)
        #expect(nextHour)
    }

    @Test func ownCostTriggersLoadSheddingAndRelaunch() {
        var budget = SelfBudget()
        let footprint: UInt64 = 30 << 20
        // 0.1% CPU over ten minutes: fine.
        let calm = (0...10).map { budget.record(uptime: Double($0) * 60, cpu: Double($0) * 0.06, footprint: footprint) }
        #expect(calm.allSatisfy { $0 == .ok })
        // Then 5% for ten minutes.
        let busy = (11...21).map {
            budget.record(uptime: Double($0) * 60, cpu: 0.6 + Double($0 - 10) * 3, footprint: footprint)
        }
        // It sheds load once per window, not every minute.
        let shed = busy.filter { if case .shedLoad = $0 { true } else { false } }
        #expect(shed.count == 1)
        #expect(busy.filter { $0 != .ok }.count == 1)
        let leak = budget.record(uptime: 2000, cpu: 100, footprint: 300 << 20)
        #expect(leak == .relaunch(footprint: 300 << 20))
    }

    @Test func pausedOptionalWorkResumes() {
        let heartbeat = Heartbeat(now: 0)
        heartbeat.pauseOptionalWork(for: 60, now: 0)
        #expect(heartbeat.optionalWorkPaused(now: 59_000_000_000))
        #expect(!heartbeat.optionalWorkPaused(now: 60_000_000_000))
    }
}
