import RocheCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        TabView {
            GeneralSettings(model: model).tabItem { Label("General", systemImage: "gearshape") }
            MemorySettings(settings: $model.settings).tabItem { Label("Memory", systemImage: "memorychip") }
            DiskSettings(settings: $model.settings, newPath: $model.watchlistDraft).tabItem {
                Label("Disk", systemImage: "internaldrive")
            }
        }
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

struct GeneralSettings: View {
    @Bindable var model: AppModel

    static let monitors = [
        ("NeoHtop", "com.neohtop.dev"),
        ("Activity Monitor", RocheSettings.fallbackActivityMonitorBundleID),
    ]

    var body: some View {
        Form {
            Toggle(
                "Open Roche at login",
                isOn: Binding(get: { model.loginItemEnabled }, set: { model.setLoginItem($0) }))
            if let error = model.loginItemError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }

            Picker("Activity monitor", selection: $model.settings.activityMonitorBundleID) {
                ForEach(Self.monitors, id: \.1) { Text($0.0).tag($0.1) }
                if !Self.monitors.contains(where: { $0.1 == model.settings.activityMonitorBundleID }) {
                    Text(model.settings.activityMonitorBundleID).tag(model.settings.activityMonitorBundleID)
                }
            }
            TextField("Bundle identifier", text: $model.settings.activityMonitorBundleID)
                .font(.body.monospaced())
            Text("Opened when the app using the most memory can't be quit with a button, such as a background process.")
                .font(.caption).foregroundStyle(.secondary)

            LabeledContent("Notifications") {
                HStack {
                    Text(model.notificationsAllowed ? "Allowed" : "Off").foregroundStyle(.secondary)
                    if !model.notificationsAllowed {
                        Button("Open Settings…", action: SystemActions.openNotificationSettings)
                    }
                    Button("Send Test Notifications") {
                        Task { await model.sendTestNotifications() }
                    }
                    .disabled(model.sendingTest)
                }
            }
            Text("Sends a memory and a disk notification describing your Mac right now, with working buttons.")
                .font(.caption).foregroundStyle(.secondary)

            LabeledContent("Full Disk Access") {
                HStack {
                    Text(model.fullDiskAccess ? "Allowed" : "Off").foregroundStyle(.secondary)
                    Button("Permissions…") { model.showSetup?() }
                }
            }
            Text("Without it, Roche skips Downloads, Documents and app data so macOS doesn't ask you about them.")
                .font(.caption).foregroundStyle(.secondary)

            Button("Restore Default Settings") { model.settings = RocheSettings() }
        }
        .formStyle(.grouped)
        .task { await model.refreshPermissions() }
    }
}

struct MemorySettings: View {
    @Binding var settings: RocheSettings

    var body: some View {
        Form {
            Section {
                LabeledContent("Swap traffic") {
                    Stepper(
                        "\(Int(settings.thrashing.swapRate / 1_048_576)) MB/s",
                        value: Binding(
                            get: { settings.thrashing.swapRate / 1_048_576 },
                            set: { settings.thrashing.swapRate = $0 * 1_048_576 }),
                        in: 5...500, step: 5)
                }
                LabeledContent("Averaged over") {
                    Stepper(
                        "\(Int(settings.thrashing.window)) seconds", value: $settings.thrashing.window, in: 15...300,
                        step: 15)
                }
                LabeledContent("Or critical pressure for") {
                    Stepper(
                        "\(Int(settings.thrashing.criticalDuration)) seconds",
                        value: $settings.thrashing.criticalDuration,
                        in: 10...600, step: 10)
                }
            } header: {
                Text("Alert when memory pressure is up and")
            }
            Section {
                LabeledContent("Calm for") {
                    Stepper(
                        "\(Int(settings.thrashing.exitDuration / 60)) minutes",
                        value: minutes($settings.thrashing.exitDuration), in: 1...30)
                }
                LabeledContent("Remind me every") {
                    Stepper(
                        "\(Int(settings.thrashing.renotifyAfter / 60)) minutes",
                        value: minutes($settings.thrashing.renotifyAfter), in: 5...120, step: 5)
                }
            } header: {
                Text("An episode ends when swapping has been")
            }
        }
        .formStyle(.grouped)
    }
}

struct DiskSettings: View {
    @Binding var settings: RocheSettings
    @Binding var newPath: String

    var body: some View {
        Form {
            Section("Alert when") {
                LabeledContent("Full within") {
                    Stepper(
                        "\(Int(settings.disk.forecastHorizon / 3600)) hours",
                        value: Binding(
                            get: { settings.disk.forecastHorizon / 3600 },
                            set: { settings.disk.forecastHorizon = $0 * 3600 }),
                        in: 1...24)
                }
                LabeledContent("and less free than") {
                    Stepper(
                        "\(Int(settings.disk.forecastFreeFraction * 100))%",
                        value: Binding(
                            get: { settings.disk.forecastFreeFraction * 100 },
                            set: { settings.disk.forecastFreeFraction = $0 / 100 }),
                        in: 5...100, step: 5)
                }
                LabeledContent("Or full within") {
                    Stepper(
                        "\(Int(settings.disk.urgentHorizon / 60)) minutes",
                        value: minutes($settings.disk.urgentHorizon),
                        in: 5...120, step: 5)
                }
                LabeledContent("Or less free than") {
                    HStack {
                        Stepper(
                            "\(settings.disk.floorBytes / 1_000_000_000) GB",
                            value: Binding(
                                get: { Double(settings.disk.floorBytes) / 1e9 },
                                set: { settings.disk.floorBytes = UInt64($0 * 1e9) }),
                            in: 1...500)
                        Text("or")
                        Stepper(
                            "\(Int(settings.disk.floorFraction * 100))%",
                            value: Binding(
                                get: { settings.disk.floorFraction * 100 },
                                set: { settings.disk.floorFraction = $0 / 100 }),
                            in: 0...50)
                    }
                }
                Text("The free-space floor is whichever of the two is larger.").font(.caption).foregroundStyle(
                    .secondary)
            }
            Section {
                List {
                    ForEach(settings.watchlist, id: \.self) { path in
                        Text(path).font(.body.monospaced())
                    }
                    .onDelete { settings.watchlist.remove(atOffsets: $0) }
                }
                .frame(minHeight: 120)
                HStack {
                    TextField("~/path/to/folder", text: $newPath).font(.body.monospaced())
                    Button("Add") {
                        let path = newPath.trimmingCharacters(in: .whitespaces)
                        if !path.isEmpty, !settings.watchlist.contains(path) { settings.watchlist.append(path) }
                        newPath = ""
                    }
                    .disabled(!RocheSettings.isValidWatchlistEntry(newPath))
                    Button("Defaults") { settings.watchlist = RocheSettings.defaultWatchlist }
                }
            } header: {
                Text("Folders sized every hour")
            } footer: {
                Text(
                    "Roche also sizes any folder where files change. These are checked hourly regardless, because some growth (disk images, snapshots) doesn't show up as file changes. `*` matches one folder name."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private func minutes(_ binding: Binding<TimeInterval>) -> Binding<Double> {
    Binding(get: { binding.wrappedValue / 60 }, set: { binding.wrappedValue = $0 * 60 })
}
