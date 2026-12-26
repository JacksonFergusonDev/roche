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

    /// Feeds a budget one reading a minute at steady total and sizing CPU shares, from `start` for `minutes`.
    func readings(
        _ budget: inout SelfBudget, from start: Int, minutes: Int, total: Double, sizing: Double
    ) -> [SelfBudget.Decision] {
        (start...start + minutes).map { minute in
            budget.record(
                uptime: Double(minute) * 60, cpu: Double(minute) * 60 * total, sizing: Double(minute) * 60 * sizing,
                footprint: 30 << 20)
        }
    }

    func count(_ decisions: [SelfBudget.Decision]) -> (shed: Int, over: Int) {
        (
            decisions.count { if case .shedLoad = $0 { true } else { false } },
            decisions.count { if case .overBudget = $0 { true } else { false } }
        )
    }

    @Test func sizingIsPausedOnlyWhenItIsMuchOfTheOverrun() {
        var calm = SelfBudget()
        let quiet = readings(&calm, from: 0, minutes: 30, total: 0.001, sizing: 0.001)
        #expect(quiet.allSatisfy { $0 == .ok })
        // The averages logged on a real Mac, with sizing inside its budget: something else is using the CPU.
        for total in [0.0202, 0.0237, 0.0441] {
            var budget = SelfBudget()
            let decisions = count(readings(&budget, from: 0, minutes: 30, total: total, sizing: 0.004))
            #expect(decisions.shed == 0)
            #expect(decisions.over == 3)
        }
        var runaway = SelfBudget()
        #expect(count(readings(&runaway, from: 0, minutes: 10, total: 0.03, sizing: 0.02)).shed == 1)
        // Over its own budget but a small part of a much larger overrun.
        var storm = SelfBudget()
        #expect(count(readings(&storm, from: 0, minutes: 10, total: 0.10, sizing: 0.01)).shed == 0)
    }

    @Test func thePauseIsNotExtendedWhileItLasts() {
        var budget = SelfBudget()
        let decisions = readings(&budget, from: 0, minutes: 69, total: 0.05, sizing: 0.04)
        #expect(count(decisions).shed == 1)
        // Once it has ended, a sizing overrun pauses again.
        let later = readings(&budget, from: 70, minutes: 20, total: 0.05, sizing: 0.04)
        #expect(count(later).shed == 1)
    }

    @Test func aLeakRelaunches() {
        var budget = SelfBudget()
        let leak = budget.record(uptime: 2000, cpu: 100, sizing: 0, footprint: 300 << 20)
        #expect(leak == .relaunch(footprint: 300 << 20))
    }

    @Test func sizingCPUIsCountedFromTheThreadThatDidIt() {
        let heartbeat = Heartbeat()
        let sum = heartbeat.measuringSizing { (0..<3_000_000).reduce(0) { $0 &+ $1 } }
        #expect(sum > 0)
        #expect(heartbeat.sizingCPU > 0)
    }

    @Test func pausedOptionalWorkResumes() {
        let heartbeat = Heartbeat(now: 0)
        heartbeat.pauseOptionalWork(for: 60, now: 0)
        #expect(heartbeat.optionalWorkPaused(now: 59_000_000_000))
        #expect(!heartbeat.optionalWorkPaused(now: 60_000_000_000))
    }
}
