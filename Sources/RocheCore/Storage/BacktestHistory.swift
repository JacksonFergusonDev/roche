import Foundation

extension Store {
    /// Everything `Backtest` needs from the database. Samples before `since` are included for as long as the detectors
    /// need to warm up; alerts from `since` on.
    public func backtestHistory(since: TimeInterval = 0) throws -> Backtest.History {
        let from = since > 0 ? since - Backtest.warmUp : 0
        let all = try alerts(since: 0, limit: Int(Int32.max))
        let stored = all.filter { $0.time >= since }
        let decoder = JSONDecoder()
        let decoded = stored.reversed().compactMap { try? decoder.decode(Alert.self, from: Data($0.payload.utf8)) }
        // Folders deleted before `from` still need their last size as a starting point.
        let earlier = from > 0 ? try latestBucketSizes(before: from) : []
        let memory = try memorySamples(since: from)
        let disk = try diskSamples(since: from)
        return Backtest.History(
            memory: memory, apps: try appSamples(since: from), disk: disk,
            buckets: earlier + (try bucketSizes(since: from)), alerts: decoded,
            unreadableAlerts: stored.count - decoded.count,
            start: [all.last?.time, memory.first?.time, disk.first?.time].compactMap { $0 }.min())
    }
}
