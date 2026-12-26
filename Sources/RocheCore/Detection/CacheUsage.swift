import Darwin
import Foundation

/// A measured folder and the commands you can review and run in Terminal.
public struct CacheUsage: Codable, Sendable, Equatable {
    public var size: BucketSize
    public var change: Int64?
    public var guidance: CacheGuidance

    public static let maximumSampleAge: TimeInterval = 25 * 3600

    public static func report(
        sizes: [BucketSize], window: TimeInterval, now: TimeInterval, catalog: CacheCatalog
    ) -> [CacheUsage] {
        var latest: [String: BucketSize] = [:]
        var first: [String: BucketSize] = [:]
        for size in sizes where size.time <= now {
            if size.time >= now - maximumSampleAge, (latest[size.path]?.time ?? -.infinity) <= size.time {
                latest[size.path] = size
            }
            if size.time >= now - window, (first[size.path]?.time ?? .infinity) > size.time {
                first[size.path] = size
            }
        }
        return latest.values.compactMap { size -> CacheUsage? in
            guard size.status != .missing, let guidance = catalog.guidance(for: size.path) else { return nil }
            let change: Int64?
            if size.status == .ok, let start = first[size.path],
                GrowthReport.wasCreated(start, since: now - window)
            {
                change = Int64(clamping: size.bytes)
            } else if size.status == .ok, let start = first[size.path], start.status == .ok, start.time < size.time {
                change = Int64(clamping: size.bytes) - Int64(clamping: start.bytes)
            } else {
                change = nil
            }
            return CacheUsage(size: size, change: change, guidance: guidance)
        }.sorted { ($0.size.bytes, $1.size.path) > ($1.size.bytes, $0.size.path) }
    }
}

public struct CacheGuidance: Codable, Sendable, Equatable {
    public var name: String
    public var details: String
    public var preview: String?
    public var cleanup: String?
}

public struct CacheCatalog: Sendable {
    public static let orbStack = "~/Library/Group Containers/HUAQ24HBR6.dev.orbstack"
    public static let dockerDesktop = "~/Library/Containers/com.docker.docker"
    static let uvPaths = ["~/Library/Caches/uv", "~/.cache/uv"]

    public var access: FolderAccess
    public var brewCache: String?

    public init(access: FolderAccess, brewCache: String? = nil) {
        self.access = access
        self.brewCache = brewCache
    }

    public static func isContainerStorage(_ path: String, home: String) -> Bool {
        [orbStack, dockerDesktop].contains { BucketNaming.expand($0, home: home) == path }
    }

    public func guidance(for path: String, includeCargoTargets: Bool = true) -> CacheGuidance? {
        let home = access.home
        let short = BucketNaming.abbreviate(path, home: home)
        if Self.isContainerStorage(path, home: home) {
            let orb = short == Self.orbStack
            let context = orb ? "orbstack" : "desktop-linux"
            let docker = "docker --context \(context)"
            return CacheGuidance(
                name: orb ? "OrbStack storage" : "Docker Desktop storage",
                details:
                    "This folder can include images, volumes and VM data. Check Docker's breakdown and prune only unused build cache older than a week.",
                preview: docker + " system df",
                cleanup: docker + " buildx prune --builder \(context) --filter until=168h")
        }
        if Self.uvPaths.contains(short) {
            let args = " --cache-dir " + Self.quote(path)
            return CacheGuidance(
                name: "uv cache",
                details:
                    "Prune unused entries first. A full clean may require downloads and break environments installed in symlink mode.",
                preview: nil, cleanup: "uv cache prune" + args)
        }
        if short == "~/Library/Caches/Homebrew" || path == brewCache {
            let command = "HOMEBREW_CACHE=" + Self.quote(path) + " brew cleanup"
            return CacheGuidance(
                name: "Homebrew cache", details: "Preview stale downloads and old installed versions before cleaning.",
                preview: command + " --dry-run", cleanup: command)
        }
        switch short {
        case "~/.cargo/registry":
            return CacheGuidance(
                name: "Cargo downloads",
                details:
                    "Recent Cargo versions clean old downloads during builds. Each project's build output is tracked separately."
            )
        case "~/.cache/prek":
            let command = "PREK_HOME=" + Self.quote(path) + " prek cache gc"
            return CacheGuidance(
                name: "prek cache", details: "Review unused hook environments and cached repositories.",
                preview: command + " --dry-run", cleanup: command)
        case "~/.npm":
            return CacheGuidance(
                name: "npm cache", details: "Verification checks the package cache and removes unneeded cache data.",
                cleanup: "npm cache verify --cache " + Self.quote(path))
        case "~/Library/pnpm/store":
            let option = " --store-dir " + Self.quote(path)
            return CacheGuidance(
                name: "pnpm store",
                details:
                    "Check your active store path. Pruning drops unreferenced packages that pnpm can download again.",
                preview: "pnpm store path", cleanup: "pnpm store prune" + option)
        case "~/Library/Caches/ms-playwright":
            return CacheGuidance(
                name: "Playwright browsers",
                details:
                    "From your project, use its Playwright CLI to list installed browsers or uninstall the browsers for that version."
            )
        default:
            guard includeCargoTargets, isCargoTarget(path) else { return nil }
            let project = (path as NSString).deletingLastPathComponent
            // Cargo can configure intermediate output separately. Scope both directories to this measured target.
            let target = Self.quote(path)
            let command =
                "CARGO_BUILD_BUILD_DIR=" + target + " cargo clean --manifest-path "
                + Self.quote(project + "/Cargo.toml") + " --target-dir " + target
            return CacheGuidance(
                name: "Cargo build output",
                details:
                    "Finish builds in this worktree before cleaning. Cargo will rebuild these files the next time you build.",
                preview: command + " --dry-run", cleanup: command)
        }
    }

    /// Cargo places a cache tag in its target directory. Require it and a neighboring manifest before suggesting clean.
    public func isCargoTarget(_ path: String) -> Bool {
        guard path.hasPrefix(access.home + "/"), path.hasSuffix("/target"), !access.wouldPrompt(path),
            !Bucketing(home: access.home).isIgnored(path)
        else { return false }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
        let project = (path as NSString).deletingLastPathComponent
        let markers = [path + "/CACHEDIR.TAG", project + "/Cargo.toml"]
        return markers.allSatisfy { marker in
            lstat(marker, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
