/// The usual cleanup command for well-known caches, shown in details as text to copy. Roche never runs these.
public enum CleanupHints {
    public static func command(for path: String) -> String? {
        let rules: [(suffix: String, command: String)] = [
            ("/Library/Developer/CoreSimulator", "xcrun simctl delete unavailable"),
            ("/Library/Developer/Xcode/DerivedData", "rm -rf ~/Library/Developer/Xcode/DerivedData"),
            ("/Library/Caches/pnpm", "pnpm store prune"),
        ]
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return rules.first { trimmed.hasSuffix($0.suffix) }?.command
    }
}
