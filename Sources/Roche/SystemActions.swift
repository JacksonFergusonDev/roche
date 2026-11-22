import AppKit
import IOKit.ps
import RocheCore
import ServiceManagement
import os

/// Things Roche does to the system when the user clicks a button. Never forceful, never destructive.
@MainActor
enum SystemActions {
    private static let log = Logger(subsystem: Roche.logSubsystem, category: "actions")

    /// Running apps whose bundle is the group's bundle.
    static func runningApps(bundlePath: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == bundlePath }
    }

    /// Whether an app group can be quit gracefully: a running app with a menu (regular or accessory), outside
    /// /System. Daemons and command-line processes get the activity monitor button instead.
    nonisolated static func isQuittable(_ group: AppGroup) -> Bool {
        guard let bundle = group.bundlePath, !bundle.hasPrefix("/System/"),
            let identifier = Bundle(path: bundle)?.bundleIdentifier
        else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
            $0.activationPolicy != .prohibited && $0.bundleURL?.path == bundle
        }
    }

    /// Asks the app to quit, the same as choosing Quit from its menu. The app may ask to save documents.
    @discardableResult
    static func quit(bundlePath: String) -> Bool {
        let apps = runningApps(bundlePath: bundlePath)
        log.info("quitting \(bundlePath, privacy: .public) (\(apps.count) instances)")
        return apps.map { $0.terminate() }.contains(true)
    }

    static func openActivityMonitor(bundleID: String) {
        let workspace = NSWorkspace.shared
        let url =
            workspace.urlForApplication(withBundleIdentifier: bundleID)
            ?? workspace.urlForApplication(withBundleIdentifier: RocheSettings.fallbackActivityMonitorBundleID)
        guard let url else { return }
        workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    static func activityMonitorName(bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return "Activity Monitor"
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func reveal(path: String) {
        let url = URL(fileURLWithPath: BucketNaming.expand(path))
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Selects Roche.app in Finder, so it can be dragged into the Full Disk Access list.
    static func revealRoche() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Launch at login through `SMAppService`.
@MainActor
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

/// Battery state, for pausing disk sizing on low battery.
enum PowerState {
    /// True when running on battery below 20%.
    static func isLowBattery(threshold: Int = 20) -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }
        for source in sources {
            guard
                let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any]
            else { continue }
            let onBattery = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue
            let capacity = description[kIOPSCurrentCapacityKey] as? Int ?? 100
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            if onBattery && maximum > 0 && capacity * 100 / maximum < threshold { return true }
        }
        return false
    }
}
