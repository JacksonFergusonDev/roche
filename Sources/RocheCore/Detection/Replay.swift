import Foundation

/// Runs the engine over a recorded fixture and reports what it would have done.
public struct ReplayResult: Codable, Sendable {
    public struct Event: Codable, Sendable, Equatable {
        /// Seconds since the first record.
        public var offset: TimeInterval
        public var alert: Alert
        public var message: AlertMessage
        /// Whether the notification ceiling let it through. Nil when the replay didn't apply one.
        public var delivered: Bool?
    }

    public struct Transition: Codable, Sendable, Equatable {
        public var offset: TimeInterval
        public var detector: String
        public var state: String
    }

    public var duration: TimeInterval
    public var records: Int
    public var events: [Event]
    public var transitions: [Transition]
    /// The largest 45-second average swap rate seen, bytes per second (useful when tuning).
    public var peakWindowSwapRate: Double
}

public enum Replay {
    public static func run(
        _ records: [FixtureRecord], settings: RocheSettings = RocheSettings(),
        writer: MessageWriter = MessageWriter(), budget: NotificationBudget? = nil
    ) -> ReplayResult {
        var budget = budget
        var engine = MonitorEngine(settings: settings)
        let start = records.first?.time ?? 0
        var events: [ReplayResult.Event] = []
        var transitions: [ReplayResult.Transition] = []
        var thrashingState = engine.thrashing.state
        var diskState = engine.disk.state
        var peak = 0.0
        // Folder sizes raise no alerts, so a run of them goes in at once, as the app's do. One at a time, the engine
        // would trim its folder history for every row.
        var sizes: [BucketSize] = []
        for record in records {
            if case .bucket(let size) = record {
                sizes.append(size)
                continue
            }
            engine.ingest(sizes)
            sizes.removeAll(keepingCapacity: true)
            for alert in engine.ingest(record) {
                // As in the app, which notifies through the ceiling and tells the engine whether it got out.
                let delivered = budget?.allow(at: alert.time)
                events.append(
                    .init(
                        offset: alert.time - start, alert: alert, message: writer.message(for: alert),
                        delivered: delivered))
                engine.completeNotification(for: alert, accepted: delivered ?? true)
            }
            if case .memory = record { peak = max(peak, engine.thrashing.averageSwapRate) }
            if engine.thrashing.state != thrashingState {
                thrashingState = engine.thrashing.state
                transitions.append(
                    .init(offset: record.time - start, detector: "thrashing", state: thrashingState.rawValue))
            }
            if engine.disk.state != diskState {
                diskState = engine.disk.state
                transitions.append(.init(offset: record.time - start, detector: "disk", state: diskState.rawValue))
            }
        }
        return ReplayResult(
            duration: (records.last?.time ?? start) - start, records: records.count, events: events,
            transitions: transitions, peakWindowSwapRate: peak)
    }
}
