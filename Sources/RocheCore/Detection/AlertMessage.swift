import Foundation

/// A button on a notification.
public enum AlertAction: Codable, Sendable, Equatable {
    /// Quit an app gracefully (`NSRunningApplication.terminate()`).
    case quit(name: String, bundlePath: String)
    /// Open the configured activity monitor.
    case openActivityMonitor
    case showDetails(AlertKind)
    case snooze(AlertKind)
    /// Reveal a folder in Finder.
    case reveal(path: String)

    /// Stable identifier for notification action registration.
    public var identifier: String {
        switch self {
        case .quit: "quit"
        case .openActivityMonitor: "activity-monitor"
        case .showDetails: "details"
        case .snooze: "snooze"
        case .reveal: "reveal"
        }
    }
}

public struct AlertMessage: Codable, Sendable, Equatable {
    public var title: String
    public var body: String
    public var actions: [AlertAction]
    public var actionTitles: [String]

    public init(title: String, body: String, actions: [(AlertAction, String)]) {
        self.title = title
        self.body = body
        self.actions = actions.map(\.0)
        self.actionTitles = actions.map(\.1)
    }
}

/// Generates notification text from typed alerts. Snapshot tested.
public struct MessageWriter: Sendable {
    /// Display name of the configured activity monitor ("NeoHtop", "Activity Monitor").
    public var activityMonitorName: String
    /// Growth smaller than this isn't worth mentioning.
    public var memoryGrowthFloor: Int64 = 256 * 1024 * 1024

    public init(activityMonitorName: String = "Activity Monitor") {
        self.activityMonitorName = activityMonitorName
    }

    public func message(for alert: Alert) -> AlertMessage {
        switch alert {
        case .thrashing(let alert): message(for: alert)
        case .disk(let alert): message(for: alert)
        }
    }

    // MARK: Memory

    public func message(for alert: ThrashingAlert) -> AlertMessage {
        // Where the largest command-line app came from. It goes after every figure, so a cut-off notification loses
        // it and not them, and the lead is shorter to make room.
        let origin = alert.apps.prefix(3).lazy.filter { !$0.group.isApp }.compactMap { app in
            app.origin?.summary.map { "\(app.group.name): \($0)." }
        }.first
        let state = alert.pressure == .critical ? "out of memory and swapping heavily" : "swapping heavily"
        let lead = "macOS is \(state)" + (origin == nil ? ", which is why things feel slow." : ".")
        let apps = alert.apps.prefix(3).map { describe($0, withGrowth: true) }
        let appText = apps.isEmpty ? "" : apps.joined(separator: ", ") + "."
        let minutes = max(1, Int(((alert.time - alert.episodeStart) / 60).rounded()))
        let opening = alert.isReminder ? "Still swapping heavily after \(minutes) minutes." : lead
        let body = [opening, appText, origin ?? ""].filter { !$0.isEmpty }.joined(separator: " ")

        var actions: [(AlertAction, String)] = []
        if let top = alert.topApp {
            if alert.topAppQuittable, let bundle = top.bundlePath {
                actions.append((.quit(name: top.name, bundlePath: bundle), "Quit \(top.name)"))
            } else {
                actions.append((.openActivityMonitor, "Open \(activityMonitorName)"))
            }
        }
        actions.append((.showDetails(.thrashing), "Show details"))
        actions.append((.snooze(.thrashing), "Snooze 1 hour"))
        return AlertMessage(title: "Your Mac is short on memory", body: body, actions: actions)
    }

    func describe(_ app: AlertApp, withGrowth: Bool) -> String {
        var text = "\(app.group.name) \(Format.memory(app.group.footprintBytes))"
        guard withGrowth, let growth = app.growth else { return text }
        if let hour = growth.change60m, hour >= memoryGrowthFloor {
            text += " (up \(Format.memory(UInt64(hour))) in the last hour)"
        } else if let quarter = growth.change15m, quarter >= memoryGrowthFloor {
            text += " (up \(Format.memory(UInt64(quarter))) in the last 15 minutes)"
        }
        return text
    }

    // MARK: Disk

    public func message(for alert: DiskAlert) -> AlertMessage {
        let forecast = alert.forecast
        let free = Format.disk(forecast.availableBytes)
        let title: String
        let describesForecast = alert.reason == .forecast || alert.reason == .urgent
        if describesForecast, let timeToFull = forecast.timeToFull {
            title = "Your disk will be full in \(Format.duration(timeToFull))"
        } else {
            title = "Your disk is almost full (\(free) left)"
        }

        var sentences: [String] = []
        if let rate = forecast.fallingRate {
            sentences.append("\(free) free, falling about \(Format.disk(rate * 3600)) an hour.")
        } else {
            sentences.append("\(free) free of \(Format.disk(forecast.totalBytes)).")
        }
        sentences += alert.growth?.summary(namingFolders: true) ?? []
        if let snapshots = alert.snapshotCount, snapshots > 0 {
            sentences.append(
                "Time Machine holds \(snapshots) local snapshot\(snapshots == 1 ? "" : "s"), which can keep deleted files' space in use."
            )
        }

        var actions: [(AlertAction, String)] = []
        if let top = alert.topBucket {
            actions.append((.reveal(path: top.path), "Reveal \(top.displayName)"))
        }
        actions.append((.showDetails(.disk), "Show details"))
        actions.append((.snooze(.disk), "Snooze 1 hour"))
        return AlertMessage(title: title, body: sentences.joined(separator: " "), actions: actions)
    }
}
