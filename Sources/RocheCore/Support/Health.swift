import Foundation

// Whether Roche can see what it's meant to watch. One evaluation feeds `rochectl doctor` and the menu's note. See
// engineering/decisions/health.md.

public enum HealthSeverity: String, Codable, Sendable, Comparable {
    case ok, notice, problem

    private var rank: Int {
        switch self {
        case .ok: 0
        case .notice: 1
        case .problem: 2
        }
    }

    public static func < (lhs: HealthSeverity, rhs: HealthSeverity) -> Bool { lhs.rank < rhs.rank }
}

public struct HealthCheck: Codable, Sendable, Equatable {
    public enum ID: String, Codable, Sendable {
        case app, appCopies, appState, memorySamples, diskSamples, sizingPause, folderMeasurements, stuckFolders,
            fullDiskAccess, history
        case databaseSize, databaseIntegrity, databaseSchema, notifications
    }

    public var id: ID
    public var severity: HealthSeverity
    public var message: String
    /// What you can do about it, when there is something.
    public var action: String?

    public init(_ id: ID, _ severity: HealthSeverity, _ message: String, action: String? = nil) {
        self.id = id
        self.severity = severity
        self.message = message
        self.action = action
    }
}

/// Why folder measuring, which is optional work, is waiting.
public enum SizingPause: String, Codable, Sendable, CaseIterable {
    case cpu, lowBattery, lowPowerMode, heat
    /// A reason saved by a newer version.
    case unknown

    public init(from decoder: any Decoder) throws {
        self = SizingPause(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    public var reason: String {
        switch self {
        case .cpu: "Roche was using too much CPU"
        case .lowBattery: "your battery is low"
        case .lowPowerMode: "Low Power Mode is on"
        case .heat: "your Mac is hot"
        case .unknown: "of something this version doesn't know about"
        }
    }
}

/// Whether measuring has fallen behind (`BucketTracker.isBehind`).
public struct Backlog: Codable, Sendable, Equatable {
    /// When it fell behind, nil while it's keeping up.
    public var since: TimeInterval?
    /// While behind, whether a folder has been measured or walked in the last few minutes.
    public var progressing: Bool

    public init(since: TimeInterval? = nil, progressing: Bool = false) {
        self.since = since
        self.progressing = progressing
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            since: try? values.decodeIfPresent(TimeInterval.self, forKey: .since),
            progressing: (try? values.decodeIfPresent(Bool.self, forKey: .progressing)) ?? false)
    }
}

public struct SizingState: Codable, Sendable, Equatable {
    public var pause: SizingPause?
    /// Nil in state saved by a version that didn't track it.
    public var backlog: Backlog?
    /// Walks abandoned as stuck since the app started.
    public var stuckWalks: Int
    /// Whether measuring stopped until a restart because too many walks got stuck.
    public var stopped: Bool

    public init(
        pause: SizingPause? = nil, backlog: Backlog? = nil, stuckWalks: Int = 0, stopped: Bool = false
    ) {
        self.pause = pause
        self.backlog = backlog
        self.stuckWalks = stuckWalks
        self.stopped = stopped
    }

    // State may come from an older or newer Roche: what's missing or unrecognized is left out, not fatal.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pause: try? values.decodeIfPresent(SizingPause.self, forKey: .pause),
            backlog: try? values.decodeIfPresent(Backlog.self, forKey: .backlog),
            stuckWalks: (try? values.decodeIfPresent(Int.self, forKey: .stuckWalks)) ?? 0,
            stopped: (try? values.decodeIfPresent(Bool.self, forKey: .stopped)) ?? false)
    }
}

/// What only the running app knows, saved under `stateKey` whenever it changes so `rochectl` can see it. A nil field
/// means the app hasn't said, as with a database written by an older version.
public struct AppHealthState: Codable, Sendable, Equatable {
    public static let stateKey = "health.app"

    public var sizing: SizingState?
    public var fullDiskAccess: Bool?
    public var notificationsAllowed: Bool?
    public var historyPaused: Bool?

    /// Whether folder measuring is too far behind to say what's using the disk: what the app last said, or, for a
    /// database that doesn't say, many recent file events with nothing measured since.
    public func isBehind(lastMeasurement: TimeInterval?, recentEvents: Int, now: TimeInterval) -> Bool {
        if let backlog = sizing?.backlog { return backlog.since != nil }
        return recentEvents >= BucketTracker.behindEvents
            && (lastMeasurement.map { now - $0 > BucketTracker.behindAfter } ?? true)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sizing: try? values.decodeIfPresent(SizingState.self, forKey: .sizing),
            fullDiskAccess: try? values.decodeIfPresent(Bool.self, forKey: .fullDiskAccess),
            notificationsAllowed: try? values.decodeIfPresent(Bool.self, forKey: .notificationsAllowed),
            historyPaused: try? values.decodeIfPresent(Bool.self, forKey: .historyPaused))
    }

    public static func decode(_ json: String?) -> AppHealthState? {
        json.flatMap { try? JSONDecoder().decode(AppHealthState.self, from: Data($0.utf8)) }
    }

    public init(
        sizing: SizingState? = nil, fullDiskAccess: Bool? = nil, notificationsAllowed: Bool? = nil,
        historyPaused: Bool? = nil
    ) {
        self.sizing = sizing
        self.fullDiskAccess = fullDiskAccess
        self.notificationsAllowed = notificationsAllowed
        self.historyPaused = historyPaused
    }
}

public struct DatabaseHealth: Sendable, Equatable {
    public var exists: Bool
    public var bytes: UInt64?
    public var schemaVersion: Int?
    /// Why some or all of the database couldn't be read.
    public var error: String?
    /// The failure says the file itself is broken, rather than busy, locked or out of reach.
    public var damaged: Bool
    /// What `PRAGMA quick_check` found wrong; empty when it passed, nil when it wasn't run.
    public var integrityProblems: [String]?

    public init(
        exists: Bool, bytes: UInt64? = nil, schemaVersion: Int? = nil, error: String? = nil,
        integrityProblems: [String]? = nil, damaged: Bool = false
    ) {
        self.damaged = damaged
        self.exists = exists
        self.bytes = bytes
        self.schemaVersion = schemaVersion
        self.error = error
        self.integrityProblems = integrityProblems
    }
}

public struct HealthInput: Sendable {
    public enum AppStatus: Sendable, Equatable {
        /// `since` is when the app started, if known.
        case running(since: TimeInterval?)
        case notRunning
    }

    public var now: TimeInterval
    public var app: AppStatus
    /// When the Mac last woke. Nothing is overdue until it has been awake long enough.
    public var lastWake: TimeInterval?
    public var lastMemorySample: TimeInterval?
    public var lastDiskSample: TimeInterval?
    public var diskAvailableBytes: UInt64?
    public var lastMeasurement: TimeInterval?
    /// File events counted in the last half hour or so, for a database that doesn't say whether Roche is behind.
    public var recentEvents: Int
    public var state: AppHealthState
    /// Folders set aside for a week because measuring them got stuck.
    public var setAsideFolders: Int
    public var database: DatabaseHealth
    /// False when reading failed before the latest samples were in hand, so their absence means nothing.
    public var historyRead = true
    /// True when this was read from the database, so it stops where saving history stopped. The app's own readings are
    /// live whether or not they're saved.
    public var fromDatabase = false
    /// The app saved state that can't be read at all.
    public var stateUnreadable = false
    /// How many copies of the app are running, when that was counted.
    public var runningCopies = 0

    public init(
        now: TimeInterval, app: AppStatus, lastWake: TimeInterval? = nil, lastMemorySample: TimeInterval? = nil,
        lastDiskSample: TimeInterval? = nil, diskAvailableBytes: UInt64? = nil, lastMeasurement: TimeInterval? = nil,
        recentEvents: Int = 0, state: AppHealthState = AppHealthState(), setAsideFolders: Int = 0,
        database: DatabaseHealth
    ) {
        self.now = now
        self.app = app
        self.lastWake = lastWake
        self.lastMemorySample = lastMemorySample
        self.lastDiskSample = lastDiskSample
        self.diskAvailableBytes = diskAvailableBytes
        self.lastMeasurement = lastMeasurement
        self.recentEvents = recentEvents
        self.state = state
        self.setAsideFolders = setAsideFolders
        self.database = database
    }
}

public struct HealthReport: Codable, Sendable, Equatable {
    public var checks: [HealthCheck]

    public init(checks: [HealthCheck]) {
        self.checks = checks
    }

    public var status: HealthSeverity { checks.map(\.severity).max() ?? .ok }

    /// Checks that aren't ok, the most serious first, otherwise in the order they were made.
    public var attention: [HealthCheck] {
        checks.filter { $0.severity == .problem } + checks.filter { $0.severity == .notice }
    }

    /// What the menu's one line should report. Left out: what the menu already says elsewhere (notifications, Full
    /// Disk Access, storage errors), upkeep that isn't yours to do there, and folders set aside one at a time.
    public var menuAttention: [HealthCheck] {
        attention.filter {
            switch $0.id {
            case .memorySamples, .diskSamples, .sizingPause, .folderMeasurements, .history: true
            case .stuckFolders: $0.severity == .problem
            case .app, .appCopies, .appState, .fullDiskAccess, .notifications, .databaseSize, .databaseIntegrity,
                .databaseSchema:
                false
            }
        }
    }
}

public enum Health {
    /// Samples are written at least once a minute, so this is well past late.
    public static let samplesStaleAfter: TimeInterval = 5 * 60
    /// Below this much free space Roche stops adding to its history, so it never takes the last of your disk.
    public static let historyFloorBytes: UInt64 = 1_000_000_000
    public static let databaseTargetBytes: UInt64 = 100_000_000
    /// A time this far ahead of now comes from a clock that has since been set back, and says nothing.
    static let clockSlack: TimeInterval = 60

    public static func evaluate(_ input: HealthInput) -> HealthReport {
        var input = input
        let latest = input.now + clockSlack
        func known(_ time: TimeInterval?) -> TimeInterval? { time.flatMap { $0 > latest ? nil : $0 } }
        input.lastWake = known(input.lastWake)
        input.lastMemorySample = known(input.lastMemorySample)
        input.lastDiskSample = known(input.lastDiskSample)
        input.lastMeasurement = known(input.lastMeasurement)
        if case .running(let since) = input.app { input.app = .running(since: known(since)) }
        let database = databaseChecks(input.database)
        // Nothing else about a newer database can be trusted to mean what this build thinks it does.
        if (input.database.schemaVersion ?? 0) > Store.latestSchemaVersion {
            return HealthReport(checks: database.filter { $0.id == .databaseSchema })
        }
        guard case .running(let started) = input.app else {
            let app = HealthCheck(
                .app, .problem, "Roche isn't running, so nothing is being watched.", action: "Open Roche.")
            return HealthReport(checks: [app] + database)
        }
        var checks = [HealthCheck(.app, .ok, "Roche is running.")]
        if input.runningCopies > 1 {
            checks.append(
                HealthCheck(
                    .appCopies, .notice, "\(input.runningCopies) copies of Roche are running.",
                    action: "Quit all but one."))
        }
        if input.stateUnreadable {
            checks.append(HealthCheck(.appState, .notice, "Roche's saved app state couldn't be read."))
        }
        // An unreadable database says nothing about what the app has been doing.
        if input.historyRead {
            checks += watchingChecks(input, since: [started, input.lastWake].compactMap { $0 }.max())
        }
        return HealthReport(checks: checks + database)
    }

    /// Checks that only mean something while the app is running. `since` is the later of its start and the last wake.
    private static func watchingChecks(_ input: HealthInput, since: TimeInterval?) -> [HealthCheck] {
        let now = input.now
        let state = input.state
        func settled(_ limit: TimeInterval, from: TimeInterval?) -> Bool { from.map { now - $0 > limit } ?? true }
        /// The app says when it pauses history. Failing that, little free space and no new samples mean the same.
        let historyPaused =
            state.historyPaused
            ?? (input.diskAvailableBytes.map { $0 < historyFloorBytes } ?? false
                && !(input.lastMemorySample.map { now - $0 <= samplesStaleAfter } ?? false))

        // What the database stopped recording says nothing about whether it's still being read.
        let unsaved = historyPaused && input.fromDatabase

        func samples(_ id: HealthCheck.ID, _ name: String, _ last: TimeInterval?) -> HealthCheck {
            if unsaved { return HealthCheck(id, .ok, "\(name) readings aren't saved while history is paused.") }
            if let last, now - last <= samplesStaleAfter {
                return HealthCheck(id, .ok, "\(name) readings are up to date.")
            }
            guard settled(samplesStaleAfter, from: since) else {
                return HealthCheck(id, .ok, "Waiting for the first \(name.lowercased()) readings.")
            }
            let message =
                last.map {
                    "Roche hasn't recorded \(name.lowercased()) readings for \(Format.duration(now - $0))."
                } ?? "Roche hasn't recorded any \(name.lowercased()) readings."
            return HealthCheck(id, .problem, message, action: "Quit Roche and open it again.")
        }

        var checks = [
            samples(.memorySamples, "Memory", input.lastMemorySample),
            samples(.diskSamples, "Disk", input.lastDiskSample),
        ]

        let sizing = state.sizing
        let behind =
            !unsaved
            && state.isBehind(lastMeasurement: input.lastMeasurement, recentEvents: input.recentEvents, now: now)
        switch sizing?.pause {
        case .cpu?:
            checks.append(
                HealthCheck(
                    .sizingPause, behind ? .problem : .notice,
                    "Roche paused folder measuring for up to an hour to limit its own CPU use, so it can't say what's using your disk."
                ))
        case .unknown?:
            checks.append(HealthCheck(.sizingPause, .notice, "Folder measuring is paused."))
        case let pause?:
            checks.append(HealthCheck(.sizingPause, .notice, "Folder measuring is paused because \(pause.reason)."))
        case nil where sizing != nil:
            checks.append(HealthCheck(.sizingPause, .ok, "Folder measuring isn't paused."))
        case nil: break
        }

        if unsaved {
            checks.append(
                HealthCheck(.folderMeasurements, .ok, "Folder sizes aren't saved while history is paused."))
        } else if behind, settled(BucketTracker.behindAfter, from: since) {
            // A pause or a stop has its own check, and a walk in progress will get there. Reopening Roche only helps
            // when none of those is true.
            let waiting =
                sizing?.pause != nil || sizing?.stopped == true || sizing?.backlog?.progressing == true
            checks.append(
                HealthCheck(
                    .folderMeasurements, waiting ? .notice : .problem,
                    "Roche is behind on measuring folders, so it may not be able to say what's using your disk.",
                    action: waiting ? nil : "Quit Roche and open it again."))
        } else {
            let message =
                input.lastMeasurement.map { "Folders were last measured \(Format.duration(now - $0)) ago." }
                ?? "No folders measured yet."
            checks.append(HealthCheck(.folderMeasurements, .ok, message))
        }

        let aside = input.setAsideFolders
        if sizing?.stopped == true {
            checks.append(
                HealthCheck(
                    .stuckFolders, .problem,
                    "Roche stopped measuring folders after getting stuck \(sizing?.stuckWalks ?? 0) times.",
                    action: "Quit Roche and open it again."))
        } else if aside > 0 {
            checks.append(
                HealthCheck(
                    .stuckFolders, .notice,
                    "Roche is skipping \(aside) folder\(aside == 1 ? "" : "s") for up to a week because measuring \(aside == 1 ? "it" : "them") got stuck."
                ))
        } else {
            checks.append(HealthCheck(.stuckFolders, .ok, "No folders are set aside as stuck."))
        }

        switch state.fullDiskAccess {
        case false?:
            checks.append(
                HealthCheck(
                    .fullDiskAccess, .notice,
                    "Roche skips Desktop, Documents, Downloads, Pictures, Music and other apps' data without Full Disk Access.",
                    action: "Turn on Roche in System Settings › Privacy & Security › Full Disk Access."))
        case true?: checks.append(HealthCheck(.fullDiskAccess, .ok, "Full Disk Access is on."))
        case nil: break
        }

        if historyPaused {
            checks.append(
                HealthCheck(
                    .history, .notice, "Roche stopped adding to its history because less than 1 GB is free.",
                    action: "Free up some disk space."))
        } else {
            checks.append(HealthCheck(.history, .ok, "History is being saved."))
        }

        switch state.notificationsAllowed {
        case false?:
            checks.append(
                HealthCheck(
                    .notifications, .problem, "Notifications are off, so Roche can only warn you in its menu.",
                    action: "Turn on Roche in System Settings › Notifications."))
        case true?: checks.append(HealthCheck(.notifications, .ok, "Notifications are on."))
        case nil: break
        }
        return checks
    }

    private static func databaseChecks(_ database: DatabaseHealth) -> [HealthCheck] {
        guard database.exists else {
            return [HealthCheck(.history, .notice, "There's no history yet.", action: "Open Roche to start recording.")]
        }
        var checks: [HealthCheck] = []
        let moveAside = "Quit Roche, move roche.sqlite aside and open Roche again."
        if let error = database.error {
            checks.append(
                database.damaged
                    ? HealthCheck(
                        .databaseIntegrity, .problem, "Roche's history database is damaged: \(error).",
                        action: moveAside)
                    : HealthCheck(
                        .databaseIntegrity, .problem, "Roche's history database couldn't be opened: \(error)."))
        }
        if let bytes = database.bytes {
            if bytes > databaseTargetBytes {
                checks.append(
                    HealthCheck(
                        .databaseSize, .notice,
                        "Roche's history takes \(Format.disk(bytes)), over its 100 MB target.",
                        action: "Run rochectl prune."))
            } else {
                checks.append(HealthCheck(.databaseSize, .ok, "Roche's history takes \(Format.disk(bytes))."))
            }
        }
        if database.error == nil, let problems = database.integrityProblems {
            if let first = problems.first {
                checks.append(
                    HealthCheck(
                        .databaseIntegrity, .problem, "Roche's history database is damaged: \(first).",
                        action: moveAside))
            } else {
                checks.append(HealthCheck(.databaseIntegrity, .ok, "The history database passed its check."))
            }
        }
        if let version = database.schemaVersion {
            let latest = Store.latestSchemaVersion
            if version > latest {
                checks.append(
                    HealthCheck(
                        .databaseSchema, .problem, "The history database was written by a newer version of Roche.",
                        action: "Update Roche."))
            } else if version < latest {
                checks.append(
                    HealthCheck(
                        .databaseSchema, .notice, "The history database is from an older version of Roche.",
                        action: "Open the latest Roche to update it."))
            } else {
                checks.append(HealthCheck(.databaseSchema, .ok, "The history database is current."))
            }
        }
        return checks
    }
}
