import Foundation

/// What a growth report can honestly say. The alert, the menu and `rochectl disk` all word themselves from this.
extension GrowthReport {
    /// Free space falling by less than this isn't worth explaining.
    static let smallestDrop: Int64 = 100_000_000

    /// How many folders an alert names.
    static let namedFolders = 3

    /// Folders that grew enough to mention: 100 MB, or a twentieth of a smaller drop, and never under 10 MB.
    public var meaningful: [BucketGrowth] {
        let floor = freeDrop >= Self.smallestDrop ? min(Self.smallestDrop, max(10_000_000, freeDrop / 20)) : 100_000_000
        return buckets.filter { $0.change >= floor }
    }

    /// Whether the folders an alert names account for at least half of the drop.
    public var explainsMostOfDrop: Bool {
        freeDrop >= Self.smallestDrop
            && meaningful.prefix(Self.namedFolders).map(\.change).reduce(0, +) >= freeDrop - freeDrop / 2
    }

    /// Sentences about the drop and what accounts for it. An alert names the folders; the menu and `rochectl disk`
    /// list them next to this text, so they leave the names out.
    public func summary(namingFolders: Bool) -> [String] {
        let span = Format.window(window)
        let named = meaningful.prefix(Self.namedFolders)
        let names = named.map { "\($0.displayName) \(Format.diskChange($0.change))" }.joined(separator: ", ")
        guard freeDrop >= Self.smallestDrop else {
            return namingFolders && !named.isEmpty ? ["Grew in the last \(span): \(names)."] : []
        }
        var sentences = ["Free space fell \(Format.disk(Double(freeDrop))) in the last \(span)."]
        if named.isEmpty {
            sentences.append("Roche couldn't find which folders used the space.")
        } else if explainsMostOfDrop {
            sentences.append(
                namingFolders ? "Most of it: \(names)." : "The largest folders listed account for most of it.")
        } else {
            if namingFolders { sentences.append("Found growing: \(names).") }
            sentences.append("Most of the drop isn't accounted for.")
        }
        return sentences
    }
}
