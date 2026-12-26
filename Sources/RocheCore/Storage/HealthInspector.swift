import Foundation

/// Gathers what `Health.evaluate` needs from a database, without writing to it or creating it.
public enum HealthInspector {
    /// `runningSince` answers whether the app is running: pass nil when that can't be asked, as for a copy of a
    /// database, and recent samples in it decide instead.
    public static func input(
        databaseURL url: URL, now: TimeInterval, lastWake: TimeInterval?, appStatus: HealthInput.AppStatus?
    ) async -> HealthInput {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return HealthInput(
                now: now, app: appStatus ?? .notRunning, lastWake: lastWake, database: DatabaseHealth(exists: false))
        }
        do {
            let store = try Store(readingOnly: url)
            var input = HealthInput(
                now: now, app: appStatus ?? .notRunning, lastWake: lastWake,
                database: DatabaseHealth(
                    exists: true, bytes: store.fileSize(), schemaVersion: await store.schemaVersion))
            // A newer or broken database may not answer these; the schema and integrity checks say why.
            input.database.integrityProblems = try await store.integrityProblems()
            let memory = try await store.latestMemorySample()
            let disk = try await store.latestDiskSample()
            input.lastMemorySample = memory?.time
            input.lastDiskSample = disk?.time
            input.diskAvailableBytes = disk?.availableBytes
            input.lastMeasurement = try await store.latestMeasurementTime()
            // Events are counted by the hour, so the latest may be as late as the end of that hour.
            input.lastEvents = try await store.latestEventHour().map { min($0 + 3600, now) }
            let state = try await store.allState()
            input.state = decode(AppHealthState.self, state[AppHealthState.stateKey]) ?? AppHealthState()
            if var quarantine = decode(SizingQuarantine.self, state["sizing.quarantine"]) {
                quarantine.expire(now: now)
                input.setAsideFolders = quarantine.paths.count
            }
            if appStatus == nil {
                let newest = [memory?.time, disk?.time].compactMap { $0 }.max()
                let fresh = newest.map { now - $0 <= Health.samplesStaleAfter } ?? false
                input.app = fresh ? .running(since: nil) : .notRunning
            }
            return input
        } catch {
            return HealthInput(
                now: now, app: appStatus ?? .notRunning, lastWake: lastWake,
                database: DatabaseHealth(exists: true, error: "\(error)"))
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ json: String?) -> T? {
        json.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }
}
