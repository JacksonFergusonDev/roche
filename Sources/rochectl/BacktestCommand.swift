import ArgumentParser
import Foundation
import RocheCore

struct BacktestCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backtest",
        abstract: "Replay your recorded history through the detectors and score the alerts.",
        discussion:
            "Reads the database and changes nothing. Give any threshold to compare it with the default rules side by side."
    )

    @OptionGroup var output: OutputOptions
    @OptionGroup var database: DatabaseOptions
    @Option(help: "Only score this far back, for example 48h or 7d. Defaults to everything.")
    var since: String?
    @Option(help: "Thrashing swap threshold, in MB/s.")
    var swapThreshold: Double?
    @Option(help: "Minutes before an ongoing memory problem notifies again.")
    var renotifyMinutes: Double?
    @Option(help: "Shortest wait before a repeat disk notification, in minutes.")
    var diskRenotifyMinutes: Double?
    @Option(help: "Low disk floor in GB. The larger of this and 5% of the disk applies.")
    var diskFloor: Double?
    @Option(help: "Warn when the disk will be full within this many minutes.")
    var urgentMinutes: Double?

    struct Payload: Encodable {
        var current: Backtest.Report
        var changed: Backtest.Report?
    }

    var overrides: Backtest.Overrides {
        Backtest.Overrides(
            swapThresholdMB: swapThreshold, renotifyMinutes: renotifyMinutes,
            diskRenotifyMinutes: diskRenotifyMinutes, diskFloorGB: diskFloor, urgentMinutes: urgentMinutes)
    }

    func validate() throws {
        guard overrides.isValid else { throw ValidationError("Thresholds must be numbers that aren't negative.") }
    }

    func run() async throws {
        var start: TimeInterval = 0
        if let since {
            guard let seconds = DurationParser.seconds(since) else {
                throw ValidationError("Can't read \(since). Use forms like 90m, 24h or 7d.")
            }
            start = Date().timeIntervalSince1970 - seconds
        }
        let store = try await database.openForReading()
        // With no history there's still a payload for --json, as `doctor` gives one.
        if store == nil, !output.json { return }
        let history = try await store?.backtestHistory(since: start) ?? Backtest.History()
        let current = Backtest.run(history, since: start)
        let changed = overrides.settings.map { Backtest.run(history, settings: $0, since: start) }
        if output.json { return try Output.json(Payload(current: current, changed: changed)) }
        print(Self.render(current, changed: changed))
    }

    static func render(_ current: Backtest.Report, changed: Backtest.Report?) -> String {
        var lines: [String] = []
        func period(_ name: String, _ coverage: Backtest.Coverage?) {
            guard let coverage else {
                lines.append("  \(name): none")
                return
            }
            lines.append(
                "  \(name): \(date(coverage.from)) to \(date(coverage.until)), \(days(coverage.monitored)) watched, \(coverage.gaps) gap\(coverage.gaps == 1 ? "" : "s")"
            )
        }
        lines.append("What can be replayed:")
        period("disk", current.diskReplayed)
        period("memory", current.memoryReplayed)
        lines.append("Memory alerts can only be replayed over the memory period. Snoozes aren't replayed.")
        lines.append(
            "Roche saves no samples with under 1 GB free, so the worst shortages are gaps too, like sleep. Their lowest point comes from stored alerts where there are any."
        )
        if let from = current.storedAlertsFrom, let until = current.storedAlertsUntil {
            lines.append("Alerts Roche raised at the time (\"stored\"): \(date(from)) to \(date(until)).")
            lines.append(
                "Stored alerts came from whichever version was running. Low disk and delay figures for them only cover the replayed periods."
            )
        }
        if current.unreadableStoredAlerts > 0 {
            lines.append("\(current.unreadableStoredAlerts) stored alerts couldn't be read and are left out.")
        }

        var scores = [("stored", current.stored), ("replayed", current.replayed)]
        if let changed { scores.append(("changed", changed.replayed)) }
        var rows = [[""] + scores.map(\.0)]
        func row(_ label: String, _ value: (Backtest.Score) -> String) {
            rows.append([label] + scores.map { value($0.1) })
        }
        row("Alerts") { "\($0.alerts)" }
        row("Held by the hourly ceiling") { $0.heldByCeiling.map(String.init) ?? "-" }
        row("Critical disk alerts") { "\($0.criticalAlerts)" }
        func kind(_ name: String, _ counts: @escaping (Backtest.Score) -> Backtest.Counts) {
            row("\(name) alerts") { "\(counts($0).alerts)" }
            row("  episodes") { "\(counts($0).episodes)" }
            row("  repeats") { "\(counts($0).repeats)" }
            row("  repeats with nothing new") { "\(counts($0).repeatsWithNothingNew)" }
            row("  in the replayed period") { "\(counts($0).inReplayedPeriod)" }
            row("  per watched day of it") { rate(counts($0).perWatchedDay) }
            row("  per calendar day, all") { rate(counts($0).perCalendarDay) }
        }
        kind("Memory", \.memory)
        kind("Disk", \.disk)
        row("Low disk periods") { "\($0.lowDiskPeriods.count)" }
        row("  without an alert") { "\($0.missedPeriods)" }
        row("Warning time, median") { duration($0.warningTime?.median, of: $0.warningTime) }
        row("Warning time, shortest") { duration($0.warningTime?.minimum, of: $0.warningTime) }
        row("Thrashing delay, median") { duration($0.thrashingDelay?.median, of: $0.thrashingDelay) }
        row("Thrashing delay, longest") { duration($0.thrashingDelay?.maximum, of: $0.thrashingDelay) }
        row("Drop explained, median") {
            $0.explainedShare.map { "\(Int(($0.median * 100).rounded()))% (\($0.count))" } ?? "-"
        }
        row("Drops with folders unmeasured") { "\($0.unmeasuredDrops)" }
        lines.append("")
        lines.append(Output.table(rows, rightAligned: Set(1...scores.count)))
        lines.append("")
        lines.append(contentsOf: [
            "Per watched day: alerts in the replayed period over the time that kind's samples cover, comparable across columns. Per calendar day: every stored alert over all the time scored, not comparable with the replay.",
            "Episode: alerts of one kind, each within \(Int(Backtest.episodeGap / 60)) minutes of the one before. Repeat: any alert after the first in its episode.",
            "Nothing new: a memory repeat with the same top app and no higher pressure; a disk repeat with no stronger reason and free space less than \(Int(Backtest.meaningfulDiskFall * 100))% lower.",
            "Low disk period: free space under the alert floor, until it has been back above it for 30 minutes. Without an alert: none from an hour before it to its end.",
            "Warning time: from a period's first alert to critical free space, or else its lowest point. Periods with a gap on the way are left out.",
            "Thrashing delay: from swapping reaching the threshold and staying there to the episode's first alert.",
            "Drop explained: the share of a disk alert's drop that its named folders grew by (alerts counted). Alerts with no folder measurements to compare are counted apart.",
        ])
        return lines.joined(separator: "\n")
    }

    static func rate(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "-"
    }

    static func duration(_ seconds: Double?, of spread: Backtest.Spread?) -> String {
        guard let seconds, let spread else { return "-" }
        let text =
            seconds < 120
            ? "\(Int(seconds.rounded())) s"
            : seconds < 7200 ? "\(Int((seconds / 60).rounded())) min" : String(format: "%.1f h", seconds / 3600)
        return "\(text) (\(spread.count))"
    }

    static func days(_ seconds: TimeInterval) -> String {
        seconds < 2 * 86_400
            ? String(format: "%.1f hours", seconds / 3600) : String(format: "%.1f days", seconds / 86_400)
    }

    static func date(_ time: TimeInterval) -> String {
        Date(timeIntervalSince1970: time).formatted(date: .abbreviated, time: .shortened)
    }
}
