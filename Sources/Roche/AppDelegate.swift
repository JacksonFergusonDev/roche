import AppKit
import RocheCore
import SwiftUI
import UserNotifications
import os

/// Owns the status item and popover, and receives notification responses.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var iconTimer: Timer?
    private var debugObserver: NSObjectProtocol?
    private let log = Logger(subsystem: Roche.logSubsystem, category: "app")

    /// Distributed notification `rochectl replay --post` sends. Only honoured when the `DebugAlerts` default is on.
    static let debugAlertNotification = Notification.Name("me.jacksonferguson.roche.debug.alert")

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))
        statusItem = item

        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: MenuView(model: model))
        model.showPopover = { [weak self] section in self?.show(section) }

        observeIcon()
        installDebugChannel()
        Task { await model.start() }
        if let index = CommandLine.arguments.firstIndex(of: "--render-menu"),
            CommandLine.arguments.indices.contains(index + 1)
        {
            renderMenu(to: CommandLine.arguments[index + 1])
        }
    }

    /// Development aid: after a few samples, renders each popover section to PNG files and quits.
    /// `open build/Roche.app --args --render-menu /tmp/roche-menu`
    private func renderMenu(to prefix: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(15))
            for section in AppModel.Section.allCases {
                model.section = section
                let view = NSHostingView(
                    rootView: MenuView(model: model).background(Color(nsColor: .windowBackgroundColor)))
                view.frame.size = view.fittingSize
                view.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(300))
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(prefix)-\(section.rawValue).png"))
            }
            NSApp.terminate(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let model = model
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await model.stop()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: Status item

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            show(nil)
        }
    }

    func show(_ section: AppModel.Section?) {
        if let section { model.section = section }
        guard let button = statusItem?.button else { return }
        Task { await model.refreshPermissions() }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// Updates the menu bar symbol whenever the snapshot's state changes.
    private func observeIcon() {
        withObservationTracking {
            updateIcon(model.snapshot)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeIcon() }
        }
    }

    private func updateIcon(_ snapshot: MonitorSnapshot) {
        let (symbol, description): (String, String) =
            if snapshot.isAlerting {
                ("gauge.with.dots.needle.100percent", "Roche: needs attention")
            } else if snapshot.thrashingState == .elevated {
                ("gauge.with.dots.needle.67percent", "Roche: memory pressure is up")
            } else {
                ("gauge.with.dots.needle.33percent", "Roche: all clear")
            }
        guard statusItem?.button?.toolTip != description else { return }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        image?.isTemplate = true
        statusItem?.button?.image = image
        statusItem?.button?.toolTip = description
    }

    // MARK: Debug channel

    private func installDebugChannel() {
        guard UserDefaults.standard.bool(forKey: "DebugAlerts") else { return }
        log.info("debug alert channel enabled")
        debugObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.debugAlertNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let json = notification.object as? String,
                let alert = try? JSONDecoder().decode(Alert.self, from: Data(json.utf8))
            else { return }
            MainActor.assumeIsolated {
                guard let model = self?.model else { return }
                Task { await model.postExternal(alert) }
            }
        }
    }

    // MARK: Notifications

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let (action, _) = Notifier.action(from: response)
        guard let action else { return }
        await MainActor.run { model.perform(action) }
    }
}
