import AppKit
import Observation
import RocheCore
import os

/// The app's state on the main actor: the latest snapshot for the menu, settings, and the actions buttons call.
@MainActor
@Observable
final class AppModel {
    enum Section: String, CaseIterable {
        case overview, memory, disk
    }

    private(set) var snapshot = MonitorSnapshot()
    var section: Section = .overview
    private(set) var notificationsAllowed = true
    private(set) var fullDiskAccess = FolderAccess.probeFullDiskAccess()
    private(set) var loginItemEnabled = LoginItem.isEnabled
    private(set) var loginItemError: String?
    private(set) var sendingTest = false
    /// The watchlist path being typed in Settings. Kept here because SwiftUI's `@State` macro needs Xcode's plugins.
    var watchlistDraft = ""
    /// The Full Disk Access hint in the Disk tab; it hides after you open setup from it or dismiss it.
    private(set) var showFullDiskAccessHint = !UserDefaults.standard.bool(forKey: "fullDiskAccessHintDismissed")
    var settings: RocheSettings {
        didSet {
            // Every change passes through the guardrails; assigning here doesn't call didSet again.
            let clean = settings.sanitized()
            if clean != settings { settings = clean }
            guard settings != oldValue else { return }
            saveSettings()
            notifier.writer = MessageWriter(
                activityMonitorName: SystemActions.activityMonitorName(bundleID: settings.activityMonitorBundleID))
            let settings = settings
            Task {
                await monitor?.update(settings: settings)
                await attributor?.apply(settings)
            }
            onSettingsChange?(settings)
        }
    }

    /// Set by the app delegate: shows the popover at a section.
    var showPopover: ((Section) -> Void)?
    /// Set by the app delegate: shows the setup window.
    var showSetup: (() -> Void)?
    /// Whether the setup window has been shown once. Until then it asks for permissions, not the app at launch.
    static let setupShownKey = "setupShown"
    var onSettingsChange: ((RocheSettings) -> Void)?

    private let notifier = Notifier()
    private(set) var monitor: Monitor?
    private var attributor: Attributor?
    private var terminationObserver: NSObjectProtocol?
    private var lastNotificationCheck: TimeInterval = 0
    private let log = Logger(subsystem: Roche.logSubsystem, category: "app")
    private static let settingsKey = "settings"

    init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey).map(RocheSettings.decode) ?? RocheSettings()
        notifier.writer = MessageWriter(
            activityMonitorName: SystemActions.activityMonitorName(bundleID: settings.activityMonitorBundleID))
    }

    func start() async {
        // After first-run setup, ask for notifications if macOS hasn't asked yet (no prompt otherwise). On first run
        // the setup window asks instead, next to the other permissions.
        let asksForNotifications = UserDefaults.standard.bool(forKey: Self.setupShownKey)
        let heartbeat = Heartbeat()
        StallWatcher.shared.watch(heartbeat)
        let monitor = Monitor(
            settings: settings, heartbeat: heartbeat,
            isQuittable: SystemActions.isQuittable,
            onSnapshot: { [weak self] snapshot in await self?.apply(snapshot) },
            onAlert: { [weak self] alert in await self?.notifier.post(alert) ?? false }
        )
        self.monitor = monitor
        if asksForNotifications {
            Task { await setNotificationsAllowed(await notifier.requestAuthorization()) }
        }
        await monitor.start()
        let attributor = Attributor(monitor: monitor, heartbeat: heartbeat)
        self.attributor = attributor
        await attributor.start(settings: settings)
        // When an app quits, measure apps again right away so its memory leaves the list now, not at the next sample.
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { _ in
            Task { await monitor.refreshApps() }
        }
    }

    /// Measures apps now, for example when the menu opens.
    func refreshApps() {
        Task { await monitor?.refreshApps() }
    }

    func setMenuOpen(_ open: Bool) {
        Task { await monitor?.setMenuOpen(open) }
    }

    func stop() async {
        if let terminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver) }
        await attributor?.stop()
        await monitor?.stop()
    }

    private func apply(_ snapshot: MonitorSnapshot) {
        self.snapshot = snapshot
        // Notifications can be turned off in System Settings while Roche runs; look again once an hour.
        let now = Date().timeIntervalSince1970
        guard now - lastNotificationCheck >= 3600,
            UserDefaults.standard.bool(forKey: Self.setupShownKey)
        else { return }
        lastNotificationCheck = now
        Task { await setNotificationsAllowed(await notifier.isAuthorized()) }
    }

    private func setNotificationsAllowed(_ allowed: Bool) async {
        notificationsAllowed = allowed
        await monitor?.setNotificationsAllowed(allowed)
    }

    func refreshPermissions() async {
        await setNotificationsAllowed(await notifier.isAuthorized())
        loginItemEnabled = LoginItem.isEnabled
        fullDiskAccess = FolderAccess.probeFullDiskAccess()
    }

    /// Asks for notification permission; once you've answered macOS's prompt, opens the setting instead.
    func requestNotifications() async {
        await setNotificationsAllowed(await notifier.requestAuthorization())
        if !notificationsAllowed { SystemActions.openNotificationSettings() }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    // MARK: Actions

    func perform(_ action: AlertAction) {
        switch action {
        case .quit(_, let bundlePath):
            SystemActions.quit(bundlePath: bundlePath)
        case .openActivityMonitor:
            SystemActions.openActivityMonitor(bundleID: settings.activityMonitorBundleID)
        case .showDetails(let kind):
            showPopover?(kind == .thrashing ? .memory : .disk)
        case .snooze(let kind):
            let duration = settings.snoozeDuration
            Task { await monitor?.snooze(kind, for: duration) }
        case .reveal(let path):
            SystemActions.reveal(path: path)
        }
    }

    func dismissFullDiskAccessHint() {
        showFullDiskAccessHint = false
        UserDefaults.standard.set(true, forKey: "fullDiskAccessHintDismissed")
    }

    func snoozeAll() {
        let duration = settings.snoozeDuration
        Task { await monitor?.snooze(nil, for: duration) }
    }

    func endSnooze() {
        Task { await monitor?.endSnooze() }
    }

    func setLoginItem(_ enabled: Bool) {
        do {
            try LoginItem.set(enabled)
            loginItemError = LoginItem.needsApproval ? "Allow Roche in System Settings › General › Login Items." : nil
        } catch {
            loginItemError = "Couldn't change the login item: \(error.localizedDescription)"
        }
        loginItemEnabled = LoginItem.isEnabled
    }

    /// Posts a notification of each kind describing the current state, marked as a test.
    func sendTestNotifications() async {
        sendingTest = true
        defer { sendingTest = false }
        if !notificationsAllowed { await setNotificationsAllowed(await notifier.requestAuthorization()) }
        guard let monitor else { return }
        for alert in await monitor.testAlerts() {
            await notifier.post(alert, test: true)
        }
    }

    /// Posts an alert from outside (the debug channel used by `rochectl replay --post`).
    func postExternal(_ alert: Alert) async {
        let alert = alert.restamped(to: Date().timeIntervalSince1970)
        await notifier.post(alert)
        await monitor?.save(alert)
    }
}
