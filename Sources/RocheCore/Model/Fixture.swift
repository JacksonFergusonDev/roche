import Foundation

/// One line of a recorded fixture: a memory reading, an app sample or a disk sample.
/// Encoded as a flat JSON object with a `kind` field, one object per line.
public enum FixtureRecord: Codable, Sendable, Equatable {
    case memory(MemorySample)
    case apps(AppSample)
    case disk(DiskSample)
    /// A directory size, for disk attribution fixtures.
    case bucket(BucketSize)

    private enum Kind: String, Codable { case memory, apps, disk, bucket }
    private enum CodingKeys: String, CodingKey { case kind }

    public var time: TimeInterval {
        switch self {
        case .memory(let sample): sample.time
        case .apps(let sample): sample.time
        case .disk(let sample): sample.time
        case .bucket(let size): size.time
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .memory: self = .memory(try MemorySample(from: decoder))
        case .apps: self = .apps(try AppSample(from: decoder))
        case .disk: self = .disk(try DiskSample(from: decoder))
        case .bucket: self = .bucket(try BucketSize(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .memory(let sample):
            try container.encode(Kind.memory, forKey: .kind)
            try sample.encode(to: encoder)
        case .apps(let sample):
            try container.encode(Kind.apps, forKey: .kind)
            try sample.encode(to: encoder)
        case .disk(let sample):
            try container.encode(Kind.disk, forKey: .kind)
            try sample.encode(to: encoder)
        case .bucket(let size):
            try container.encode(Kind.bucket, forKey: .kind)
            try size.encode(to: encoder)
        }
    }
}

/// Reads and writes fixtures as JSON lines.
public enum FixtureCodec {
    public static func encodeLine(_ record: FixtureRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(record)
        data.append(0x0A)
        return data
    }

    public static func decode(_ data: Data) throws -> [FixtureRecord] {
        let decoder = JSONDecoder()
        var records: [FixtureRecord] = []
        for (index, line) in data.split(separator: 0x0A).enumerated() {
            let trimmed = line.drop(while: { $0 == 0x20 || $0 == 0x09 })
            guard !trimmed.isEmpty, trimmed.first != UInt8(ascii: "#") else { continue }
            do {
                records.append(try decoder.decode(FixtureRecord.self, from: Data(trimmed)))
            } catch {
                throw SamplingError("fixture line \(index + 1): \(error)")
            }
        }
        return records.sorted { $0.time < $1.time }
    }

    public static func load(_ url: URL) throws -> [FixtureRecord] {
        try decode(Data(contentsOf: url))
    }
}
