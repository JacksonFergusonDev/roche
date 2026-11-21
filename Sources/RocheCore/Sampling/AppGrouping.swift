/// Groups processes by the app they belong to.
public enum AppGrouping {
    /// The group for an executable path: the outermost `*.app` component, so helpers inside an app's bundle count
    /// toward the app. Processes outside any bundle are grouped by executable name.
    public static func group(forPath path: String) -> (key: String, name: String, bundlePath: String?) {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        if let index = components.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) {
            let bundle = components[...index].joined(separator: "/")
            let name = String(components[index].dropLast(4))
            return (bundle, name, bundle)
        }
        let name = components.last.map(String.init) ?? path
        return (name.isEmpty ? path : name, name.isEmpty ? path : name, nil)
    }

    /// Groups processes and returns the `limit` largest groups by combined footprint.
    public static func topGroups(_ processes: [ProcessRecord], limit: Int = 20) -> [AppGroup] {
        var groups: [String: AppGroup] = [:]
        var largest: [String: UInt64] = [:]
        for process in processes {
            let (key, name, bundlePath) = group(forPath: process.path)
            var entry =
                groups[key]
                ?? AppGroup(
                    key: key, name: name, bundlePath: bundlePath, footprintBytes: 0, processCount: 0,
                    largestPID: process.pid)
            entry.footprintBytes += process.footprintBytes
            entry.processCount += 1
            if process.footprintBytes > largest[key, default: 0] {
                largest[key] = process.footprintBytes
                entry.largestPID = process.pid
            }
            groups[key] = entry
        }
        return groups.values
            .sorted { ($0.footprintBytes, $1.key) > ($1.footprintBytes, $0.key) }
            .prefix(limit)
            .map { $0 }
    }
}
