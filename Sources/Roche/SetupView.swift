import RocheCore
import SwiftUI

/// The permissions Roche needs, asked for together in one window on first launch, so you aren't interrupted by
/// prompts later. Each row turns green as soon as macOS reports the permission.
struct SetupView: View {
    @Bindable var model: AppModel
    var done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up Roche").font(.title2.weight(.semibold))
                Text("Set these once and Roche won't need to ask you again.")
                    .foregroundStyle(.secondary)
            }

            PermissionRow(
                title: "Notifications",
                detail: "So Roche can warn you when memory or disk is running out.",
                granted: model.notificationsAllowed
            ) {
                Button("Allow Notifications") { Task { await model.requestNotifications() } }
            }

            PermissionRow(
                title: "Full Disk Access",
                detail:
                    "So Roche can see which folders are growing, including Downloads, Documents and app data, without macOS asking you about each one. Roche reads folder sizes only, never what's in your files.",
                granted: model.fullDiskAccess
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button("Open Full Disk Access Settings", action: SystemActions.openFullDiskAccessSettings)
                        Button("Show Roche in Finder", action: SystemActions.revealRoche)
                    }
                    Text(
                        "Turn on Roche in the list. If it isn't there, drag Roche from the Finder window into the list."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            }

            PermissionRow(
                title: "Open at login",
                detail: "So Roche keeps watching after you restart.",
                granted: model.loginItemEnabled
            ) {
                Toggle(
                    "Open Roche at login",
                    isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem($0) })
                )
                .toggleStyle(.switch)
                if let error = model.loginItemError {
                    Text(error).font(.caption).foregroundStyle(.orange)
                }
            }

            Divider()
            HStack {
                Text(
                    model.fullDiskAccess
                        ? "You're all set."
                        : "Without Full Disk Access, Roche skips the folders macOS protects and still warns you about memory and free space."
                )
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

private struct PermissionRow<Controls: View>: View {
    var title: String
    var detail: String
    var granted: Bool
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(granted ? .green : .secondary)
                .accessibilityLabel(granted ? "Granted" : "Not granted")
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !granted { controls }
            }
        }
    }
}
