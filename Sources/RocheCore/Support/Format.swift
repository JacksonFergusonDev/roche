import Foundation

/// Number formatting shared by messages, the menu and rochectl.
public enum Format {
    /// Memory sizes use binary units, as Activity Monitor does ("9.1 GB").
    public static func memory(_ bytes: UInt64) -> String { scaled(Double(bytes), base: 1024) }
    public static func memory(_ bytes: Double) -> String { scaled(bytes, base: 1024) }

    /// Disk sizes use decimal units, as Finder does ("18 GB").
    public static func disk(_ bytes: UInt64) -> String { scaled(Double(bytes), base: 1000) }
    public static func disk(_ bytes: Double) -> String { scaled(bytes, base: 1000) }

    /// A signed disk change, for growth reports ("+14 GB", "-2.1 GB").
    public static func diskChange(_ bytes: Int64) -> String {
        (bytes < 0 ? "-" : "+") + disk(Double(bytes.magnitude))
    }

    /// A memory throughput ("21 MB/s").
    public static func rate(_ bytesPerSecond: Double) -> String { memory(bytesPerSecond) + "/s" }

    /// "about 40 minutes", "about 2 hours", "less than a minute".
    public static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "less than a minute" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) minute\(minutes == 1 ? "" : "s")" }
        let hours = seconds / 3600
        if hours < 10 {
            let rounded = (hours * 2).rounded() / 2
            let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
            return "about \(text) hour\(rounded == 1 ? "" : "s")"
        }
        if hours < 48 { return "about \(Int(hours.rounded())) hours" }
        return "about \(Int((hours / 24).rounded())) days"
    }

    /// "15 minutes", "1 hour", "3 hours", for window names.
    public static func window(_ seconds: TimeInterval) -> String {
        if seconds < 3600 {
            let minutes = Int(seconds / 60)
            return "\(minutes) minute\(minutes == 1 ? "" : "s")"
        }
        let hours = Int(seconds / 3600)
        return hours == 1 ? "hour" : "\(hours) hours"
    }

    static func scaled(_ value: Double, base: Double) -> String {
        let units = ["bytes", "KB", "MB", "GB", "TB", "PB"]
        var amount = value.magnitude
        var unit = 0
        while amount >= base && unit < units.count - 1 {
            amount /= base
            unit += 1
        }
        let sign = value < 0 ? "-" : ""
        if unit == 0 { return "\(sign)\(Int(amount)) bytes" }
        // Two significant figures below 10, whole numbers above: "9.1 GB", "18 GB", "512 MB".
        let text = amount < 9.95 ? String(format: "%.1f", amount) : String(Int(amount.rounded()))
        return "\(sign)\(text) \(units[unit])"
    }
}

/// Parses durations such as "10m", "3h", "45s", "2d" for command-line options.
public enum DurationParser {
    public static func seconds(_ text: String) -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let plain = Double(trimmed) { return plain >= 0 ? plain : nil }
        guard let unit = trimmed.last, let value = Double(trimmed.dropLast()), value >= 0 else { return nil }
        switch unit {
        case "s": return value
        case "m": return value * 60
        case "h": return value * 3600
        case "d": return value * 86_400
        default: return nil
        }
    }
}
