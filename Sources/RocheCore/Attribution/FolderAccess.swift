import Darwin
import Foundation

/// Which folders Roche may read without making macOS ask you for permission.
///
/// macOS guards some folders with a prompt ("Roche would like to access files in your Downloads folder", "…data from
/// other apps"). Full Disk Access covers them all at once, so Roche asks for that once in its setup window and, until
/// it's granted, stays out of these folders entirely: no reads, no listings, no prompts. Other protected folders,
/// such as `~/Library/Mail`, deny reads silently and are reported as unreadable instead.
public struct FolderAccess: Sendable, Equatable {
    public var home: String
    public var fullDiskAccess: Bool

    public init(home: String = NSHomeDirectory(), fullDiskAccess: Bool) {
        self.home = home
        self.fullDiskAccess = fullDiskAccess
    }

    /// The current state, probed now.
    public static func current(home: String = NSHomeDirectory()) -> FolderAccess {
        FolderAccess(home: home, fullDiskAccess: probeFullDiskAccess(home: home))
    }

    /// Folders that make macOS show a permission prompt when an app without Full Disk Access reads them.
    public var promptingFolders: [String] {
        ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Library/Containers", "Library/Group Containers"]
            .map { home + "/" + $0 }
    }

    /// Whether reading `path` could make macOS ask for permission.
    public func wouldPrompt(_ path: String) -> Bool {
        guard !fullDiskAccess else { return false }
        return promptingFolders.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Folders a walk must not enter, because entering them would prompt.
    public var skipped: Set<String> { fullDiskAccess ? [] : Set(promptingFolders) }

    /// Full Disk Access lets an app open the privacy databases, which are otherwise denied without a prompt.
    public static func probeFullDiskAccess(home: String = NSHomeDirectory()) -> Bool {
        probeFullDiskAccess(candidates: probeFiles(home: home))
    }

    /// The system database comes first: recent macOS versions have no per-user one, so probing only that file
    /// reported "not granted" even with access.
    static func probeFiles(home: String) -> [String] {
        [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
    }

    /// True when any candidate opens. A missing file says nothing about access, so the probe only fails when every
    /// candidate is missing or denied.
    static func probeFullDiskAccess(candidates: [String]) -> Bool {
        candidates.contains { path in
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { return false }
            close(fd)
            return true
        }
    }
}
