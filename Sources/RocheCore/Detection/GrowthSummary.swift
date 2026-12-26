import Foundation

/// What a growth report can honestly say. The alert, the menu and `rochectl disk` all word themselves from this.
extension GrowthReport {
    /// Free space falling by less than this isn't worth explaining.
    static let smallestDrop: Int64 = 100_000_000

    /// How many folders an alert names.
    static let namedFolders = 3

    /// How old the newest folder measurement may be before Roche says it hasn't measured folders recently.
    public static let staleAfter: TimeInterval = 30 * 60
    /// The same while folder measuring is paused: a couple of skipped passes is enough to miss what's happening.
    public static let stalePausedAfter: TimeInterval = 10 * 60

    /// Notes whether the newest folder measurement, at `lastMeasured`, is too old to explain what's happening now.
    public mutating func noteMeasurements(last lastMeasured: TimeInterval?, now: TimeInterval, paused: Bool = false) {
        let limit = paused ? Self.stalePausedAfter : Self.staleAfter
        unmeasured = lastMeasured.map { now - $0 > limit } ?? true
    }

    /// Folders that grew enough to mention: 100 MB, or a twentieth of a smaller drop, and never under 10 MB.
    public var meaningful: [BucketGrowth] {
        let floor = freeDrop >= Self.smallestDrop ? min(Self.smallestDrop, max(10_000_000, freeDrop / 20)) : 100_000_000
        return buckets.filter { $0.change >= floor }
    }

    /// How much the folders an alert names grew together.
    public var namedGrowth: Int64 { meaningful.prefix(Self.namedFolders).map(\.change).reduce(0, +) }

    /// Whether the named folders grew by more than twice the drop, as clones and reinstalled files can: then their
    /// growth doesn't say where the space went.
    private var outgrowsDrop: Bool { namedGrowth / 2 > freeDrop }

    /// Whether the folders an alert names account for at least half of the drop.
    public var explainsMostOfDrop: Bool {
        freeDrop >= Self.smallestDrop && namedGrowth >= freeDrop - freeDrop / 2 && !outgrowsDrop
    }

    /// Sentences about the drop and what accounts for it. An alert names the folders; the menu and `rochectl disk`
    /// list them next to this text, so they leave the names out.
    public func summary(namingFolders: Bool) -> [String] {
        let span = Format.window(window)
        let named = meaningful.prefix(Self.namedFolders)
        let names = named.map { "\($0.displayName) \(Format.diskChange($0.change))" }.joined(separator: ", ")
        let stale = unmeasured == true
        guard freeDrop >= Self.smallestDrop else {
            var sentences = namingFolders && !named.isEmpty ? ["Grew in the last \(span): \(names)."] : []
            if stale { sentences.append("Roche hasn't measured folders recently.") }
            return sentences
        }
        var sentences = ["Free space fell \(Format.disk(Double(freeDrop))) in the last \(span)."]
        if named.isEmpty {
            sentences.append(
                stale
                    ? "Roche hasn't measured folders recently, so it can't say what used the space."
                    : "Roche couldn't find which folders used the space.")
            return sentences
        } else if explainsMostOfDrop {
            sentences.append(
                namingFolders ? "Most of it: \(names)." : "The largest folders listed account for most of it.")
        } else if outgrowsDrop {
            if namingFolders { sentences.append("Found growing: \(names).") }
            sentences.append("The folders grew more than free space fell, so not all of it may be new space.")
        } else {
            if namingFolders { sentences.append("Found growing: \(names).") }
            sentences.append("Most of the drop isn't accounted for.")
        }
        if stale { sentences.append("Roche hasn't measured folders recently, so this may be out of date.") }
        return sentences
    }
}
