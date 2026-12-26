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
        let shown = Array(alert.apps.prefix(3))
        let explained = explained(among: shown)
        let state = alert.pressure == .critical ? "out of memory and swapping heavily" : "swapping heavily"
        // With an origin to show, the lead is shorter to make room for it.
        let lead = "macOS is \(state)" + (explained == nil ? ", which is why things feel slow." : ".")
        let minutes = max(1, Int(((alert.time - alert.episodeStart) / 60).rounded()))
        let opening = alert.isReminder ? "Still swapping heavily after \(minutes) minutes." : lead
        let body = ([opening] + appSentences(shown, explained: explained)).joined(separator: " ")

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

    /// Which of the listed apps to say the origin of: the largest command-line one, if it matters beside the top
    /// app. A smaller one never stands in for it when its origin is unknown.
    private func explained(among apps: [AlertApp]) -> (index: Int, origin: String)? {
        guard let index = apps.firstIndex(where: { !$0.group.isApp }), let origin = apps[index].origin?.brief,
            apps[index].group.footprintBytes >= apps[0].group.footprintBytes / 4
        else { return nil }
        return (index, origin)
    }

    /// The apps as one list, or with the explained app in a sentence of its own, so its origin and figures stay
    /// together and apart from the others'.
    private func appSentences(_ apps: [AlertApp], explained: (index: Int, origin: String)?) -> [String] {
        func list(_ apps: some Sequence<AlertApp>) -> [String] {
            let text = apps.map { describe($0, withGrowth: true) }.joined(separator: ", ")
            return text.isEmpty ? [] : [text + "."]
        }
        guard let explained else { return list(apps) }
        let app = apps[explained.index]
        var sentence = "\(app.group.name) (\(explained.origin)) \(Format.memory(app.group.footprintBytes))"
        if let growth = growthText(app) { sentence += ", \(growth)" }
        return list(apps[..<explained.index]) + [sentence + "."] + list(apps[(explained.index + 1)...])
    }

    func describe(_ app: AlertApp, withGrowth: Bool) -> String {
        let text = "\(app.group.name) \(Format.memory(app.group.footprintBytes))"
        guard withGrowth, let growth = growthText(app) else { return text }
        return "\(text) (\(growth))"
    }

    private func growthText(_ app: AlertApp) -> String? {
        if let hour = app.growth?.change60m, hour >= memoryGrowthFloor {
            return "up \(Format.memory(UInt64(hour))) in the last hour"
        }
        if let quarter = app.growth?.change15m, quarter >= memoryGrowthFloor {
            return "up \(Format.memory(UInt64(quarter))) in the last 15 minutes"
        }
        return nil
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
