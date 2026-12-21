import Foundation

/// Runs the engine over a recorded fixture and reports what it would have done.
public struct ReplayResult: Codable, Sendable {
    public struct Event: Codable, Sendable, Equatable {
        /// Seconds since the first record.
        public var offset: TimeInterval
        public var alert: Alert
        public var message: AlertMessage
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
        writer: MessageWriter = MessageWriter()
    ) -> ReplayResult {
        var engine = MonitorEngine(settings: settings)
        let start = records.first?.time ?? 0
        var events: [ReplayResult.Event] = []
        var transitions: [ReplayResult.Transition] = []
        var thrashingState = engine.thrashing.state
        var diskState = engine.disk.state
        var peak = 0.0
        for record in records {
            for alert in engine.ingest(record) {
                events.append(.init(offset: alert.time - start, alert: alert, message: writer.message(for: alert)))
                engine.completeNotification(for: alert, accepted: true)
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
