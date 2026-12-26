import Foundation
import Testing

@testable import RocheCore

@Suite struct OriginTextTests {
    private let gib: UInt64 = 1 << 30

    private func app(_ name: String, _ gb: UInt64, origin: ProcessOrigin? = nil, bundle: Bool = false) -> AlertApp {
        AlertApp(
            group: AppGroup(
                key: name, name: name, bundlePath: bundle ? "/Applications/\(name).app" : nil,
                footprintBytes: gb * gib, processCount: 1, largestPID: 1),
            growth: nil, origin: origin)
    }

    private func alert(_ apps: [AlertApp], reminder: Bool = false) -> ThrashingAlert {
        ThrashingAlert(
            time: 600, episodeStart: 0, pressure: .warning, swapRate: 0, physicalBytes: 16 * gib, apps: apps,
            topAppQuittable: false, isReminder: reminder)
    }

    private let origin = ProcessOrigin(app: "Terminal", project: "my-app")

    @Test func theNotificationNamesTheOriginAfterEveryFigure() {
        let apps = [app("Browser", 9, bundle: true), app("test-runner", 40, origin: origin), app("cc", 2)]
        let message = MessageWriter().message(for: alert(apps))
        #expect(
            message.body
                == "macOS is swapping heavily. Browser 9.0 GB, test-runner 40 GB, cc 2.0 GB. test-runner: my-app, started from Terminal."
        )
        #expect(message.actionTitles == ["Open Activity Monitor", "Show details", "Snooze 1 hour"])
    }

    @Test func onlyTheLargestCommandLineAppIsExplained() {
        let other = ProcessOrigin(project: "other")
        let apps = [app("test-runner", 40, origin: origin), app("cc", 2, origin: other)]
        let body = MessageWriter().message(for: alert(apps, reminder: true)).body
        #expect(
            body
                == "Still swapping heavily after 10 minutes. test-runner 40 GB, cc 2.0 GB. test-runner: my-app, started from Terminal."
        )
    }

    @Test func anUnknownOriginLeavesTheMessageAsItWas() {
        let body = MessageWriter().message(for: alert([app("test-runner", 40, origin: ProcessOrigin())])).body
        #expect(body == "macOS is swapping heavily, which is why things feel slow. test-runner 40 GB.")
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
