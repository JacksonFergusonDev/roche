import Foundation
import Testing

@testable import RocheCore

@Suite struct OriginTextTests {
    private let gib: UInt64 = 1 << 30

    private func app(
        _ name: String, _ gb: UInt64, up: UInt64? = nil, origin: ProcessOrigin? = nil, bundle: Bool = false
    ) -> AlertApp {
        AlertApp(
            group: AppGroup(
                key: name, name: name, bundlePath: bundle ? "/Applications/\(name).app" : nil,
                footprintBytes: gb * gib, processCount: 1, largestPID: 1),
            growth: up.map { AppGrowth(change15m: nil, change60m: Int64($0 * gib)) }, origin: origin)
    }

    private func alert(_ apps: [AlertApp], reminder: Bool = false) -> ThrashingAlert {
        ThrashingAlert(
            time: 960, episodeStart: 0, pressure: .warning, swapRate: 0, physicalBytes: 16 * gib, apps: apps,
            topAppQuittable: false, isReminder: reminder)
    }

    private func body(_ apps: [AlertApp], reminder: Bool = false) -> String {
        MessageWriter().message(for: alert(apps, reminder: reminder)).body
    }

    private let origin = ProcessOrigin(app: "Terminal", project: "my-app")

    @Test func theNotificationPutsTheOriginBesideTheName() {
        let apps = [
            app("test-runner", 40, up: 12, origin: origin), app("Slack", 12, up: 1, bundle: true),
            app("Browser", 11, bundle: true),
        ]
        let message = MessageWriter().message(for: alert(apps))
        #expect(
            message.body
                == "macOS is swapping heavily. test-runner (my-app, from Terminal) 40 GB, up 12 GB in the last hour. Slack 12 GB (up 1.0 GB in the last hour), Browser 11 GB."
        )
        #expect(message.actionTitles == ["Open Activity Monitor", "Show details", "Snooze 1 hour"])
    }

    @Test func aCommandLineAppBelowTheTopKeepsItsPlace() {
        let apps = [app("Browser", 20, bundle: true), app("test-runner", 10, origin: origin), app("cc", 2)]
        #expect(
            body(apps, reminder: true)
                == "Still swapping heavily after 16 minutes. Browser 20 GB. test-runner (my-app, from Terminal) 10 GB. cc 2.0 GB."
        )
    }

    @Test func aSmallOrUnknownCommandLineAppIsNotExplained() {
        let lead = "macOS is swapping heavily, which is why things feel slow. "
        #expect(
            body([app("Browser", 40, bundle: true), app("cc", 2, origin: origin)])
                == lead + "Browser 40 GB, cc 2.0 GB.")
        // The next one down doesn't stand in for an unknown one.
        #expect(body([app("test-runner", 40), app("cc", 20, origin: origin)]) == lead + "test-runner 40 GB, cc 20 GB.")
        #expect(
            body([app("test-runner", 40, up: 3, origin: ProcessOrigin())])
                == lead + "test-runner 40 GB (up 3.0 GB in the last hour).")
    }

    @Test func theShortFormSaysWhatIsPartial() {
        #expect(
            ProcessOrigin(app: "Terminal", project: "my-app", mostlyProject: true).brief
                == "mostly my-app, from Terminal")
        #expect(ProcessOrigin(app: "Terminal", projectCount: 3).brief == "3 projects, from Terminal")
        #expect(ProcessOrigin(app: "Terminal", mostlyApp: true).brief == "mostly from Terminal")
    }

    /// The payload as builds before origins decode it.
    private struct OldApp: Codable, Equatable {
        var group: AppGroup
        var growth: AppGrowth?
    }

    @Test func storedAlertsReadBothWays() throws {
        let new = app("test-runner", 40, origin: origin)
        let data = try JSONEncoder().encode(Alert.thrashing(alert([new])))
        #expect(try JSONDecoder().decode(Alert.self, from: data) == .thrashing(alert([new])))
        let old = try JSONDecoder().decode(OldApp.self, from: JSONEncoder().encode(new))
        #expect(old == OldApp(group: new.group, growth: nil))
        let upgraded = try JSONDecoder().decode(AlertApp.self, from: JSONEncoder().encode(old))
        #expect(upgraded == app("test-runner", 40))
    }

    @Test func originsReachTheAlertWithoutChangingWhenItIsSent() {
        var engine = MonitorEngine()
        let group = app("test-runner", 40).group
        func memory(_ time: TimeInterval) -> [Alert] {
            engine.ingest(MemorySample(time: time, pressure: .critical, swapInRate: 100 * MB, swapOutRate: 0))
        }
        _ = engine.ingest(AppSample(time: 0, groups: [group]))
        engine.origins = ["test-runner": origin]
        let first = stride(from: 0.0, through: 120, by: 5).flatMap { memory($0) }
        #expect(first.count == 1)
        guard case .thrashing(let raised) = first.first else { return }
        #expect(raised.apps.first?.origin == origin)
        engine.origins = ["test-runner": ProcessOrigin(project: "other")]
        let again = engine.ingest(AppSample(time: 700, groups: [group]))
        #expect(again.isEmpty)
    }
}
