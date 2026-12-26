import CoreServices
import Foundation
import Synchronization

/// A batch of changed directories from the file system.
public struct FileEventBatch: Sendable {
    public var paths: [String]
    /// The newest event ID in the batch, to persist and resume from.
    public var lastEventID: UInt64
    /// Set when FSEvents dropped events and the caller should rescan rather than trust the paths.
    public var mustRescan: Bool
}

/// A source of changed directories.
public protocol FileEventSource: Sendable {
    func start(since eventID: UInt64?, handler: @escaping @Sendable (FileEventBatch) -> Void) -> Bool
    func stop()
}

/// One FSEvents stream with directory-level events (no per-file events) and about ten seconds of latency, so the
/// system coalesces bursts before waking Roche.
public final class FSEventStreamSource: FileEventSource {
    public let root: String
    public let latency: TimeInterval
    private let state = Mutex<State>(State())
    private let queue = DispatchQueue(label: "me.jacksonferguson.roche.fsevents", qos: .utility)

    private struct State: @unchecked Sendable {
        // FSEventStreamRef is an opaque pointer only touched under the mutex or on `queue`.
        var stream: FSEventStreamRef?
        var box: Unmanaged<HandlerBox>?
    }

    final class HandlerBox: Sendable {
        let handler: @Sendable (FileEventBatch) -> Void
        init(_ handler: @escaping @Sendable (FileEventBatch) -> Void) { self.handler = handler }
    }

    public init(root: String = "/System/Volumes/Data", latency: TimeInterval = 10) {
        self.root = root
        self.latency = latency
    }

    /// The volume's FSEvents database UUID. Event IDs are only meaningful with the same UUID.
    public static func volumeUUID(path: String = "/System/Volumes/Data") -> String? {
        var info = stat()
        guard stat(path, &info) == 0, let uuid = FSEventsCopyUUIDForDevice(info.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    public static var currentEventID: UInt64 { FSEventsGetCurrentEventId() }

    @discardableResult
    public func start(since eventID: UInt64?, handler: @escaping @Sendable (FileEventBatch) -> Void) -> Bool {
        stop()
        let box = Unmanaged.passRetained(HandlerBox(handler))
        var context = FSEventStreamContext(
            version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, pathsPointer, flagsPointer, idsPointer in
            guard let info else { return }
            let box = Unmanaged<HandlerBox>.fromOpaque(info).takeUnretainedValue()
            // C strings, not CF types: bridging an array of CFStrings costs more than everything else done per event.
            let paths = pathsPointer.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var lastID: UInt64 = 0
            var rescan = false
            var kept: [String] = []
            kept.reserveCapacity(count)
            for index in 0..<count {
                let flags = Int(flagsPointer[index])
                lastID = max(lastID, idsPointer[index])
                if flags & kFSEventStreamEventFlagHistoryDone != 0 { continue }
                if flags
                    & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                        | kFSEventStreamEventFlagKernelDropped) != 0
                {
                    rescan = true
                }
                kept.append(String(cString: paths[index]))
            }
            box.handler(FileEventBatch(paths: kept, lastEventID: lastID, mustRescan: rescan))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
        guard
            let stream = FSEventStreamCreate(
                nil, callback, &context, [root] as CFArray,
                eventID.map { FSEventStreamEventId($0) } ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency, flags)
        else {
            box.release()
            return false
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            box.release()
            return false
        }
        state.withLock {
            $0.stream = stream
            $0.box = box
        }
        return true
    }

    public func stop() {
        let (stream, box) = state.withLock { state -> (FSEventStreamRef?, Unmanaged<HandlerBox>?) in
            defer {
                state.stream = nil
                state.box = nil
            }
            return (state.stream, state.box)
        }
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        box?.release()
    }

    deinit { stop() }
}
