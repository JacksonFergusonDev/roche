import Foundation
import SQLite3

/// Gathers what `Health.evaluate` needs from a database, without writing to it or creating it.
public enum HealthInspector {
    /// `runningSince` answers whether the app is running: pass nil when that can't be asked, as for a copy of a
    /// database, and recent samples in it decide instead.
    public static func input(
        databaseURL url: URL, now: TimeInterval, lastWake: TimeInterval?, appStatus: HealthInput.AppStatus?
    ) async -> HealthInput {
        var input = HealthInput(
            now: now, app: appStatus ?? .notRunning, lastWake: lastWake, database: DatabaseHealth(exists: false))
        guard FileManager.default.fileExists(atPath: url.path) else { return input }
        input.database.exists = true
        input.historyRead = false
        input.fromDatabase = true

        /// Keeps the first failure; what was gathered before it still counts.
        func failed(_ error: any Error) {
            guard input.database.error == nil else { return }
            input.database.error = "\(error)"
            if let code = (error as? SQLiteError)?.code, code == SQLITE_CORRUPT || code == SQLITE_NOTADB {
                input.database.damaged = true
            }
        }

        let store: Store
        do {
            store = try Store(readingOnly: url)
        } catch {
            failed(error)
            return input
        }
        let version = await store.schemaVersion
        input.database.schemaVersion = version
        if version > Store.latestSchemaVersion { return input }
        if version == 0 {
            // An empty file: nothing has been recorded in it yet.
            input.database = DatabaseHealth(exists: false)
            input.historyRead = true
            return input
        }
        input.database.bytes = store.fileSize()
        do {
            let memory = try await store.latestMemorySample()
            let disk = try await store.latestDiskSample()
            input.lastMemorySample = memory?.time
            input.lastDiskSample = disk?.time
            input.diskAvailableBytes = disk?.availableBytes
            input.historyRead = true
            if appStatus == nil {
                let newest = [memory?.time, disk?.time].compactMap { $0 }.filter { $0 <= now + Health.clockSlack }.max()
                let fresh = newest.map { now - $0 <= Health.samplesStaleAfter } ?? false
                input.app = fresh ? .running(since: nil) : .notRunning
            }
            input.lastMeasurement = try await store.latestMeasurementTime()
            input.recentEvents = try await store.eventCount(since: now - BucketTracker.behindAfter)
            let state = try await store.allState()
            let saved = state[AppHealthState.stateKey]
            input.state = AppHealthState.decode(saved) ?? AppHealthState()
            input.stateUnreadable = saved != nil && AppHealthState.decode(saved) == nil
            if let json = state["sizing.quarantine"],
                var quarantine = try? JSONDecoder().decode(SizingQuarantine.self, from: Data(json.utf8))
            {
                quarantine.expire(now: now)
                input.setAsideFolders = quarantine.paths.count
            }
        } catch {
            failed(error)
        }
        do {
            input.database.integrityProblems = try await store.integrityProblems()
            input.database.damaged = input.database.damaged || input.database.integrityProblems?.isEmpty == false
        } catch {
            failed(error)
        }
        return input
    }
}
