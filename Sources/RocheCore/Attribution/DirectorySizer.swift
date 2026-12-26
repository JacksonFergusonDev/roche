import Darwin
import Foundation

/// The result of sizing a directory tree.
public struct SizeResult: Codable, Sendable, Equatable {
    public var path: String
    /// Allocated bytes, as `du` reports them.
    public var bytes: UInt64
    public var files: Int
    public var directories: Int
    public var status: BucketStatus
    /// Directories that couldn't be opened (EPERM, EACCES), usually for want of Full Disk Access.
    public var unreadableDirectories: Int
    public var elapsed: TimeInterval
    /// When the folder at `path` itself was created (its birth time), if the file system records one.
    public var created: TimeInterval? = nil
}

/// Measures allocated size of a directory tree.
public protocol DirectorySizer: Sendable {
    func size(_ path: String, deadline: ContinuousClock.Instant?) -> SizeResult
}

/// Sizes with `getattrlistbulk`, which returns many directory entries with their attributes per system call.
/// Symlinks are not followed, mount points are not crossed, and hard-linked files count once per walk.
public struct BulkDirectorySizer: DirectorySizer {
    public init() {}

    public func size(_ path: String, deadline: ContinuousClock.Instant? = nil) -> SizeResult {
        var walk = SizingWalk(path: path)
        walk.run(until: deadline)
        return walk.result
    }
}

/// A resumable directory walk. `run(until:)` does work until the deadline and can be called again later to continue,
/// so a large tree is sized across several passes within a time budget.
public struct SizingWalk: Sendable {
    public let path: String
    public private(set) var bytes: UInt64 = 0
    public private(set) var files = 0
    public private(set) var directories = 0
    public private(set) var unreadable = 0
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var missing = false
    public private(set) var created: TimeInterval?
    /// Directories never to enter, such as ones a watchdog found a walk stuck in. They're left out of the size.
    public var skipping: Set<String> = []
    private var pending: [String]
    private var seenLinks = Set<UInt64>()
    private var device: Int32?

    public init(path: String) {
        self.path = path
        pending = [path]
    }

    public var isFinished: Bool { pending.isEmpty }

    static func isProtectedLibrary(_ path: String) -> Bool {
        path.hasSuffix(".photoslibrary") || path.hasSuffix("/Photo Booth Library")
    }

    public var result: SizeResult {
        let status: BucketStatus =
            if missing { .missing } else if !isFinished { .partial } else if unreadable > 0 { .unreadable } else { .ok }
        return SizeResult(
            path: path, bytes: bytes, files: files, directories: directories, status: status,
            unreadableDirectories: unreadable, elapsed: elapsed, created: created)
    }

    /// Walks until finished or until `deadline` passes. Returns true when finished.
    @discardableResult
    public mutating func run(until deadline: ContinuousClock.Instant?, progress: SizingProgress? = nil) -> Bool {
        let clock = ContinuousClock()
        let start = clock.now
        defer { elapsed += (clock.now - start).seconds }
        // Never make a cloud provider download placeholder folders: reading one would fetch it over the network, and
        // a stalled provider would block this thread for good. With materialization off, placeholders fail with
        // EDEADLK and are skipped. The policy is per thread, and this method doesn't suspend, so it stays on one.
        let previousPolicy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previousPolicy >= 0 {
                setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previousPolicy)
            }
        }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        defer { progress?.leave() }
        while let directory = pending.popLast() {
            progress?.enter(directory)
            visit(directory, buffer: buffer)
            if let deadline, clock.now >= deadline { break }
        }
        return isFinished
    }

    private mutating func visit(_ directory: String, buffer: UnsafeMutableRawBufferPointer) {
        // Photos and Photo Booth libraries are privacy-protected, and opening one without access waits on the privacy
        // system instead of failing, which blocked all sizing on 2026-11-21 and 22. Skip them.
        if Self.isProtectedLibrary(directory) || skipping.contains(directory) { return }
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            let error = errno
            if directory == path && error == ENOENT {
                missing = true
            } else if error == EPERM || error == EACCES {
                unreadable += 1
            }
            return
        }
        defer { close(fd) }
        directories += 1
        if directory == path {
            var info = stat()
            if fstat(fd, &info) == 0, info.st_birthtimespec.tv_sec > 0 {
                created = TimeInterval(info.st_birthtimespec.tv_sec)
            }
        }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_DEVID)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_FILEID) | attrgroup_t(ATTR_CMN_ERROR)
        request.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)

        while true {
            let count = getattrlistbulk(fd, &request, buffer.baseAddress, buffer.count, 0)
            if count <= 0 {
                if count < 0, errno == EPERM || errno == EACCES { unreadable += 1 }
                return
            }
            var offset = 0
            for _ in 0..<count {
                let entry = buffer.baseAddress! + offset
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                parse(entry, parent: directory)
                offset += length
            }
        }
    }

    private mutating func parse(_ entry: UnsafeMutableRawPointer, parent: String) {
        var cursor = entry + MemoryLayout<UInt32>.size
        let returned = cursor.loadUnaligned(as: attribute_set_t.self)
        cursor += MemoryLayout<attribute_set_t>.size

        func has(_ group: attrgroup_t, _ bit: Int32) -> Bool { group & attrgroup_t(bit) != 0 }

        var name = ""
        if has(returned.commonattr, ATTR_CMN_NAME) {
            let reference = cursor.loadUnaligned(as: attrreference_t.self)
            let start = cursor + Int(reference.attr_dataoffset)
            name = String(cString: start.assumingMemoryBound(to: CChar.self))
            cursor += MemoryLayout<attrreference_t>.size
        }
        var entryDevice: Int32 = 0
        if has(returned.commonattr, ATTR_CMN_DEVID) {
            entryDevice = cursor.loadUnaligned(as: Int32.self)
            cursor += MemoryLayout<dev_t>.size
        }
        var type: UInt32 = 0
        if has(returned.commonattr, ATTR_CMN_OBJTYPE) {
            type = cursor.loadUnaligned(as: UInt32.self)
            cursor += MemoryLayout<fsobj_type_t>.size
        }
        var fileID: UInt64 = 0
        if has(returned.commonattr, ATTR_CMN_FILEID) {
            fileID = cursor.loadUnaligned(as: UInt64.self)
            cursor += MemoryLayout<UInt64>.size
        }
        if has(returned.commonattr, ATTR_CMN_ERROR) {
            let error = cursor.loadUnaligned(as: UInt32.self)
            cursor += MemoryLayout<UInt32>.size
            if error != 0 { return }
        }
        var linkCount: UInt32 = 1
        if has(returned.fileattr, ATTR_FILE_LINKCOUNT) {
            linkCount = cursor.loadUnaligned(as: UInt32.self)
            cursor += MemoryLayout<UInt32>.size
        }
        var allocated: Int64 = 0
        if has(returned.fileattr, ATTR_FILE_ALLOCSIZE) {
            allocated = cursor.loadUnaligned(as: Int64.self)
        }

        if device == nil { device = entryDevice }
        if type == VDIR.rawValue {
            // Stay on the starting volume, as `du -x` does.
            if entryDevice == device, !name.isEmpty { pending.append(parent + "/" + name) }
            return
        }
        if linkCount > 1 {
            guard seenLinks.insert(fileID).inserted else { return }
        }
        files += 1
        bytes &+= UInt64(max(0, allocated))
    }
}

extension Duration {
    var seconds: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
