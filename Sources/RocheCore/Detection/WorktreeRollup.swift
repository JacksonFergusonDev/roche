/// Sibling worktrees of one project are one cause: fifteen `agent-…/target` rows say less than
/// "myproject worktrees +60 GB". See engineering/decisions/bucketing.md.
enum WorktreeRollup {
    private struct Group {
        var name: String
        var members: [(container: String, bucket: BucketGrowth)] = []
    }

    /// Combines the buckets under a `worktrees` folder into one per project. Buckets elsewhere pass through, so
    /// the project's own build folder stays separate. Run after nested buckets are removed.
    static func apply(_ buckets: [BucketGrowth]) -> [BucketGrowth] {
        var result: [BucketGrowth] = []
        var groups: [String: Group] = [:]
        for bucket in buckets {
            guard let (key, container, name) = location(bucket.path) else {
                result.append(bucket)
                continue
            }
            groups[key, default: Group(name: name)].members.append((container, bucket))
        }
        result += groups.values.map(combine)
        return result
    }

    private static func combine(_ group: Group) -> BucketGrowth {
        let members = group.members.map(\.bucket)
        // Reveal needs a folder that exists: the only member, or the `worktrees` folder that grew most.
        var growth: [String: Int64] = [:]
        for member in group.members { growth[member.container, default: 0] += member.bucket.change }
        let largest = growth.max { ($0.value, $1.key) < ($1.value, $0.key) }
        let path = members.count == 1 ? members[0].path : largest?.key ?? members[0].path
        return BucketGrowth(
            path: path, startBytes: members.reduce(0) { $0 + $1.startBytes },
            endBytes: members.reduce(0) { $0 + $1.endBytes },
            status: members.contains { $0.status == .unreadable } ? .unreadable : .ok, name: group.name,
            folders: members.count)
    }

    /// For a path inside a `worktrees` folder: what to group by, that folder, and the group's name. The name is the
    /// project holding it (`app/.claude/worktrees` is "app"), or the tool when it sits in your home folder
    /// (`~/.codex/worktrees` is "codex").
    static func location(_ path: String) -> (key: String, container: String, name: String)? {
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "worktrees"), index > 0, index + 1 < parts.count else { return nil }
        let container = "/" + parts[...index].joined(separator: "/")
        var project = index - 1
        while project >= 0, parts[project].hasPrefix(".") || parts[project] == "local" { project -= 1 }
        // `/Users/<you>` is not a project.
        if project >= 0, !(project == 1 && parts[0] == "Users") {
            return ("/" + parts[...project].joined(separator: "/"), container, parts[project] + " worktrees")
        }
        let tool = parts[index - 1].hasPrefix(".") ? String(parts[index - 1].dropFirst()) : nil
        return (container, container, tool.map { $0 + " worktrees" } ?? "Worktrees")
    }
}
