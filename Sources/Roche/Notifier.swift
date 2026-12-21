import Foundation
import RocheCore
@preconcurrency import UserNotifications
import os

/// Posts alerts as notifications. Button titles depend on the alert ("Quit Google Chrome"), so each alert kind gets
/// its category re-registered with the current titles just before posting.
@MainActor
final class Notifier {
    private let center = UNUserNotificationCenter.current()
    private let log = Logger(subsystem: Roche.logSubsystem, category: "notifications")
    private var categories: [String: UNNotificationCategory] = [:]
    var writer = MessageWriter()
    /// The hard ceiling under the detectors' own rules. Test notifications you ask for don't count.
    private var budget = NotificationBudget()

    nonisolated static let actionsKey = "actions"

    func requestAuthorization() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            let status = await center.notificationSettings().authorizationStatus
            log.notice("notification authorization granted=\(granted) status=\(status.rawValue)")
            return granted
        } catch {
            log.error("authorization failed: \(error, privacy: .public)")
            return false
        }
    }

    func isAuthorized() async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    @discardableResult
    func post(_ alert: Alert, test: Bool = false) async -> Bool {
        let kind = alert.kind.rawValue
        guard test || budget.allow(at: Date().timeIntervalSince1970) else {
            log.notice("notification deferred by ceiling: \(kind, privacy: .public)")
            return false
        }
        let message = writer.message(for: alert)
        let categoryID = "roche.\(alert.kind.rawValue)"
        let actions = zip(message.actions, message.actionTitles).enumerated().map { index, pair in
            UNNotificationAction(
                identifier: "\(index):\(pair.0.identifier)", title: pair.1,
                options: pair.0.identifier == "details" ? [.foreground] : [])
        }
        categories[categoryID] = UNNotificationCategory(
            identifier: categoryID, actions: actions, intentIdentifiers: [], options: [])
        center.setNotificationCategories(Set(categories.values))

        let content = UNMutableNotificationContent()
        content.title = test ? "Test: " + message.title : message.title
        content.body = message.body
        content.categoryIdentifier = categoryID
        content.sound = test ? nil : .default
        content.interruptionLevel = .timeSensitive
        if let data = try? JSONEncoder().encode(message.actions) {
            content.userInfo = [Self.actionsKey: String(decoding: data, as: UTF8.self), "kind": alert.kind.rawValue]
        }
        // One notification per kind: a newer alert replaces the older one in Notification Center.
        let request = UNNotificationRequest(identifier: categoryID, content: content, trigger: nil)
        do {
            try await center.add(request)
            log.notice("notification accepted by macOS: \(kind, privacy: .public) test=\(test)")
            return true
        } catch {
            log.error("notification rejected: \(kind, privacy: .public) test=\(test) error=\(error, privacy: .public)")
            return false
        }
    }

    /// Decodes which action a notification response asked for.
    nonisolated static func action(from response: UNNotificationResponse) -> (AlertAction?, AlertKind?) {
        let info = response.notification.request.content.userInfo
        let kind = (info["kind"] as? String).flatMap(AlertKind.init(rawValue:))
        guard let json = info[actionsKey] as? String,
            let actions = try? JSONDecoder().decode([AlertAction].self, from: Data(json.utf8))
        else { return (nil, kind) }
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            return (kind.map { .showDetails($0) }, kind)
        }
        guard let index = response.actionIdentifier.split(separator: ":").first.flatMap({ Int($0) }),
            actions.indices.contains(index)
        else { return (nil, kind) }
        return (actions[index], kind)
    }
}
