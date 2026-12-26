import AppKit
import RocheCore
import SwiftUI
import UserNotifications
import os

/// Owns the status item and popover, and receives notification responses.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSPopoverDelegate {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var iconTimer: Timer?
    private var debugObserver: NSObjectProtocol?
    private var setupWindow: NSWindow?
    private var setupTimer: Timer?
    private let log = Logger(subsystem: Roche.logSubsystem, category: "app")

    /// Distributed notification `rochectl replay --post` sends. Only honoured when the `DebugAlerts` default is on.
    static let debugAlertNotification = Notification.Name("me.jacksonferguson.roche.debug.alert")

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))
        statusItem = item

        popover.delegate = self
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(rootView: MenuView(model: model))
        model.showPopover = { [weak self] section in self?.show(section) }
        model.showSetup = { [weak self] in self?.showSetup() }

        observeIcon()
        installDebugChannel()
        Task { await model.start() }
        let rendering = CommandLine.arguments.contains("--render-menu")
        if !rendering, !UserDefaults.standard.bool(forKey: AppModel.setupShownKey) {
            UserDefaults.standard.set(true, forKey: AppModel.setupShownKey)
            showSetup()
        }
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
            let setup = NSHostingView(
                rootView: SetupView(model: model, done: {}).background(Color(nsColor: .windowBackgroundColor)))
            setup.frame.size = setup.fittingSize
            setup.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(300))
            if let bitmap = setup.bitmapImageRepForCachingDisplay(in: setup.bounds) {
                setup.cacheDisplay(in: setup.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(prefix)-setup.png"))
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

    func popoverDidClose(_ notification: Notification) {
        model.setMenuOpen(false)
    }

    /// Opens the permissions window. While it's open, permissions are rechecked every 2 seconds, so a row turns green
    /// as soon as you grant something in System Settings.
    func showSetup() {
        popover.performClose(nil)
        if setupWindow == nil {
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Roche Setup"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: SetupView(model: model, done: { [weak window] in window?.close() }))
            window.center()
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setupTimer?.invalidate()
                    self?.setupTimer = nil
                }
            }
            setupWindow = window
        }
        Task { await model.refreshPermissions() }
        setupTimer?.invalidate()
        setupTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let model = self?.model else { return }
                Task { await model.refreshPermissions() }
            }
        }
        NSApp.activate()
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    func show(_ section: AppModel.Section?) {
        if let section { model.section = section }
        guard let button = statusItem?.button else { return }
        Task { await model.refreshPermissions() }
        model.refreshApps()
        model.setMenuOpen(true)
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
        let symbol: String
        let description: String
        if snapshot.isAlerting {
            symbol = "gauge.with.dots.needle.100percent"
            // Name the memory status when it's the cause, in the same words as the menu headline.
            description =
                snapshot.memoryStatus == .thrashing ? "Roche: \(snapshot.memoryHeadline)" : "Roche: needs attention"
        } else if snapshot.memoryStatus == .elevated || snapshot.memoryStatus == .recovering {
            symbol = "gauge.with.dots.needle.67percent"
            description = "Roche: \(snapshot.memoryHeadline)"
        } else {
            symbol = "gauge.with.dots.needle.33percent"
            description = "Roche: all clear"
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
