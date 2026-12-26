import AppKit
import RocheCore
import SwiftUI

/// The popover shown from the menu bar.
struct MenuView: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $model.section) {
                Text("Overview").tag(AppModel.Section.overview)
                Text("Memory").tag(AppModel.Section.memory)
                Text("Disk").tag(AppModel.Section.disk)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if !model.notificationsAllowed {
                Notice(
                    text: "Notifications are off, so Roche can only warn you here.",
                    button: "Turn On…", action: SystemActions.openNotificationSettings)
            }
            if let error = model.snapshot.storageError {
                Notice(text: error, button: nil, action: {})
            }
            if !model.snapshot.health.isEmpty {
                HealthNote(checks: model.snapshot.health)
            }

            switch model.section {
            case .overview: OverviewSection(model: model)
            case .memory: MemorySection(model: model)
            case .disk: DiskSection(model: model)
            }

            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380)
    }

    private var footer: some View {
        HStack {
            if let until = model.snapshot.snoozedUntil {
                Button(
                    "Snoozed until \(Date(timeIntervalSince1970: until).formatted(date: .omitted, time: .shortened))"
                ) {
                    model.endSnooze()
                }
                .help("Click to end the snooze")
            } else {
                Button("Snooze 1 Hour") { model.snoozeAll() }
            }
            Spacer()
            Button("Settings…") {
                NSApp.activate()
                openSettings()
            }
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
    }
}

struct Notice: View {
    var text: String
    var button: String?
    var action: () -> Void
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let button { Button(button, action: action).controlSize(.small) }
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Don't show this again")
            }
        }
        .padding(8)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// One quiet line about what's keeping Roche from seeing everything. Hovering lists the rest.
struct HealthNote: View {
    var checks: [HealthCheck]

    var body: some View {
        if let first = checks.first {
            Label(text(first), systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .help(checks.map(text).joined(separator: "\n"))
        }
    }

    private func text(_ check: HealthCheck) -> String {
        [check.message, check.action].compactMap { $0 }.joined(separator: " ")
    }
}

struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
    }
}

struct Row: View {
    var label: String
    var value: String
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

// MARK: Overview

struct OverviewSection: View {
    var model: AppModel
    var snapshot: MonitorSnapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "Memory")
            MemoryHeadline(snapshot: snapshot)
            AppList(model: model, apps: snapshot.apps, showGrowth: true)

            SectionTitle(text: "Disk")
            DiskHeadline(snapshot: snapshot)
            GrowthList(report: snapshot.growth, limit: 3, notedElsewhere: snapshot.notesFolderGrowth)

            if !snapshot.recentAlerts.isEmpty {
                SectionTitle(text: "Recent alerts")
                ForEach(snapshot.recentAlerts.prefix(3)) { alert in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(alert.title).font(.callout)
                        Text(Date(timeIntervalSince1970: alert.time).formatted(.relative(presentation: .named)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct MemoryHeadline: View {
    var snapshot: MonitorSnapshot

    var body: some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(headline)
            Spacer()
            Text("swap \(Format.rate(snapshot.recentSwapRate))").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var headline: String { snapshot.memoryHeadline }

    private var color: Color {
        switch snapshot.memoryStatus {
        case .thrashing: .red
        case .recovering, .elevated: .yellow
        case .calm: .green
        }
    }
}

struct DiskHeadline: View {
    var snapshot: MonitorSnapshot

    var body: some View {
        HStack {
            Circle().fill(snapshot.diskReasons.isEmpty ? Color.green : .red).frame(width: 8, height: 8)
            if let disk = snapshot.disk {
                Text("\(Format.disk(disk.availableBytes)) free")
            } else {
                Text("Measuring…")
            }
            Spacer()
            Text(trend).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var trend: String {
        guard let forecast = snapshot.forecast else { return "" }
        if let full = forecast.timeToFull, full < 7 * 86_400 {
            return "full in \(Format.duration(full).replacingOccurrences(of: "about ", with: "~"))"
        }
        return forecast.fallingRate == nil ? "not falling" : "falling slowly"
    }
}

struct AppList: View {
    var model: AppModel
    var apps: [AlertApp]
    var showGrowth: Bool

    var body: some View {
        if apps.isEmpty {
            Text("Measuring…").foregroundStyle(.secondary)
        }
        ForEach(apps, id: \.group.key) { app in
            HStack(spacing: 6) {
                AppIcon(bundlePath: app.group.bundlePath)
                VStack(alignment: .leading, spacing: 0) {
                    Text(app.group.name).lineLimit(1)
                    OriginCaption(origin: app.origin)
                }
                Spacer()
                if showGrowth, let change = app.growth?.change60m ?? app.growth?.change15m, abs(change) >= 64 << 20 {
                    Text(Format.memoryChange(change))
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(change > 0 ? .orange : .secondary)
                }
                Text(Format.memory(app.group.footprintBytes)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

/// The project and app a command-line group came from, when known.
struct OriginCaption: View {
    var origin: ProcessOrigin?

    var body: some View {
        if let text = origin?.summary {
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(text)
        }
    }
}

struct AppIcon: View {
    var bundlePath: String?
    var body: some View {
        Group {
            if let bundlePath {
                Image(nsImage: NSWorkspace.shared.icon(forFile: bundlePath))
                    .resizable()
            } else {
                Image(systemName: "terminal").resizable().scaledToFit().foregroundStyle(.secondary).padding(2)
            }
        }
        .frame(width: 16, height: 16)
    }
}

struct GrowthList: View {
    var report: GrowthReport?
    var limit: Int
    var notedElsewhere: Bool

    var body: some View {
        let growing = report?.meaningful.prefix(limit) ?? []
        if growing.isEmpty {
            Text("No folder growth measured in the last 3 hours.").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(Array(growing), id: \.path) { bucket in
            HStack {
                Text(bucket.displayName).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(Format.diskChange(bucket.change)).monospacedDigit().foregroundStyle(.secondary)
            }
            .help(BucketNaming.abbreviate(bucket.path))
        }
        if let report { GrowthCaption(report: report, notedElsewhere: notedElsewhere) }
    }
}

/// How much of the drop in free space the listed folders account for.
struct GrowthCaption: View {
    var report: GrowthReport
    /// Whether the menu's health note already says why folder growth may be missing.
    var notedElsewhere: Bool

    var body: some View {
        let text = report.summary(namingFolders: false, notedElsewhere: notedElsewhere).joined(separator: " ")
        if !text.isEmpty {
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Memory details

struct MemorySection: View {
    var model: AppModel
    var snapshot: MonitorSnapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MemoryHeadline(snapshot: snapshot)
            if let memory = snapshot.memory {
                Row(label: "Pressure", value: memory.pressure.description.capitalized)
                Row(
                    label: "Swap in / out, last 5 s",
                    value: "\(Format.rate(memory.swapInRate)) / \(Format.rate(memory.swapOutRate))")
                Row(label: "Swap, last 15 s", value: Format.rate(snapshot.recentSwapRate))
                Row(label: "Swap, 45 s average", value: Format.rate(snapshot.swapWindowRate))
                Row(label: "Compressed memory", value: Format.memory(memory.compressorBytes))
                Row(label: "Swap file in use", value: Format.memory(memory.swapUsedBytes))
            }
            SectionTitle(text: "Top apps · change over 15 min / 1 hour")
            ForEach(snapshot.apps, id: \.group.key) { app in
                HStack(spacing: 6) {
                    AppIcon(bundlePath: app.group.bundlePath)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.group.name).lineLimit(1)
                        Text(growthText(app.growth)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        OriginCaption(origin: app.origin)
                    }
                    Spacer()
                    Text(Format.memory(app.group.footprintBytes)).monospacedDigit()
                    if SystemActions.isQuittable(app.group), let bundle = app.group.bundlePath {
                        Button("Quit") { SystemActions.quit(bundlePath: bundle) }.controlSize(.small)
                    }
                }
            }
            Button("Open \(SystemActions.activityMonitorName(bundleID: model.settings.activityMonitorBundleID))") {
                SystemActions.openActivityMonitor(bundleID: model.settings.activityMonitorBundleID)
            }
            .buttonStyle(.link)
        }
    }

    private func growthText(_ growth: AppGrowth?) -> String {
        func text(_ value: Int64?) -> String { value.map(Format.memoryChange) ?? "–" }
        return "\(text(growth?.change15m)) / \(text(growth?.change60m))"
    }
}

// MARK: Disk details

struct DiskSection: View {
    var model: AppModel
    var snapshot: MonitorSnapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DiskHeadline(snapshot: snapshot)
            if let disk = snapshot.disk {
                Row(label: "Free right now", value: Format.disk(disk.availableBytes))
                Row(label: "Free including purgeable", value: Format.disk(disk.importantAvailableBytes))
                Row(label: "Disk size", value: Format.disk(disk.totalBytes))
            }
            if let forecast = snapshot.forecast {
                Row(label: "Falling", value: forecast.fallingRate.map { "\(Format.disk($0 * 3600)) an hour" } ?? "no")
                if let full = forecast.timeToFull {
                    Row(label: "Full in", value: Format.duration(full))
                }
            }
            if snapshot.freeHistory.count > 2 {
                Sparkline(values: snapshot.freeHistory.map { Double($0.availableBytes) })
                    .frame(height: 36)
                    .help("Free space over the last 6 hours")
            }
            if let count = snapshot.snapshotCount, count > 0 {
                Text(
                    "Time Machine holds \(count) local snapshot\(count == 1 ? "" : "s"). macOS deletes them when it needs the space, but until then they can keep deleted files' space in use."
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            SectionTitle(text: "Growth in the last 3 hours")
            if let report = snapshot.growth {
                ForEach(report.meaningful.prefix(6), id: \.path) { bucket in
                    BucketRow(bucket: bucket)
                }
                if report.meaningful.isEmpty {
                    Text("No folder growth measured yet.").font(.callout).foregroundStyle(.secondary)
                }
                GrowthCaption(report: report, notedElsewhere: snapshot.notesFolderGrowth)
                if !model.fullDiskAccess && model.showFullDiskAccessHint {
                    Notice(
                        text:
                            "Roche skips Downloads, Documents and app data until you give it Full Disk Access, so growth there isn't shown.",
                        button: "Set Up…",
                        action: {
                            model.dismissFullDiskAccessHint()
                            model.showSetup?()
                        },
                        dismiss: model.dismissFullDiskAccessHint)
                }
                if !report.unreadable.isEmpty {
                    Text(
                        "\(report.unreadable.count) folder\(report.unreadable.count == 1 ? " is" : "s are") partly unreadable, so \(report.unreadable.count == 1 ? "its size is" : "their sizes are") a lower bound."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !snapshot.caches.isEmpty {
                CacheList(caches: snapshot.caches)
            }
            Text("Sizes are allocated space. APFS clones and hard links can make them overcount.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

struct BucketRow: View {
    var bucket: BucketGrowth

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Button(bucket.displayName) { SystemActions.reveal(path: bucket.path) }
                    .buttonStyle(.link)
                    .help("Reveal \(BucketNaming.abbreviate(bucket.path)) in Finder")
                if bucket.status == .unreadable {
                    Image(systemName: "lock").foregroundStyle(.secondary).help("Partly unreadable")
                }
                Spacer()
                Text(Format.diskChange(bucket.change)).monospacedDigit()
                Text(Format.disk(bucket.endBytes)).monospacedDigit().foregroundStyle(.secondary)
            }
            if let command = CleanupHints.command(for: bucket.path) {
                HStack {
                    Text(command).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    CopyCommand(label: "Copy", command: command)
                }
            }
        }
    }
}

struct CacheList: View {
    var caches: [CacheUsage]

    var body: some View {
        DisclosureGroup("Caches and tool storage") {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(caches, id: \.size.path) { cache in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(BucketNaming.abbreviate(cache.size.path))
                                    .font(.caption.monospaced()).textSelection(.enabled)
                                Text(
                                    "Measured \(Date(timeIntervalSince1970: cache.size.time).formatted(.relative(presentation: .named)))"
                                )
                                .font(.caption).foregroundStyle(.secondary)
                                Text(cache.guidance.details).font(.caption).foregroundStyle(.secondary)
                                if let preview = cache.guidance.preview {
                                    CopyCommand(label: "Copy Review Command", command: preview)
                                }
                                if let cleanup = cache.guidance.cleanup {
                                    CopyCommand(label: "Copy Cleanup Command", command: cleanup)
                                }
                                Button("Reveal in Finder") { SystemActions.reveal(path: cache.size.path) }
                                    .buttonStyle(.link).font(.caption)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            HStack {
                                Text(cache.guidance.name)
                                Spacer()
                                if let change = cache.change, change != 0 {
                                    Text(Format.diskChange(change)).help("Change over the last 3 hours")
                                }
                                let prefix = cache.size.status == .ok ? "" : "≥"
                                Text(prefix + Format.disk(cache.size.bytes))
                                    .foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            .monospacedDigit()
                            .help(BucketNaming.abbreviate(cache.size.path))
                        }
                    }
                }
            }
            .frame(maxHeight: 200)
        }
    }
}

struct CopyCommand: View {
    var label: String
    var command: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        } label: {
            Label(label, systemImage: "doc.on.doc")
        }
        .buttonStyle(.link)
        .font(.caption)
        .help(command)
    }
}

struct Sparkline: View {
    var values: [Double]

    var body: some View {
        GeometryReader { geometry in
            let low = values.min() ?? 0
            let high = values.max() ?? 1
            let span = max(high - low, 1)
            Path { path in
                for (index, value) in values.enumerated() {
                    let x = geometry.size.width * CGFloat(index) / CGFloat(max(values.count - 1, 1))
                    let y = geometry.size.height * (1 - CGFloat((value - low) / span))
                    if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(.secondary, lineWidth: 1.5)
        }
    }
}
