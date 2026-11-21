import Foundation

@testable import RocheCore

/// A temporary directory removed when the value is deallocated. Tests never touch Application Support.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "roche-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
}

enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(
        "Fixtures")

    static func load(_ name: String) throws -> [FixtureRecord] {
        try FixtureCodec.load(directory.appendingPathComponent("\(name).jsonl"))
    }

    static func memory(_ records: [FixtureRecord]) -> [MemorySample] {
        records.compactMap { if case .memory(let sample) = $0 { sample } else { nil } }
    }

    static func disk(_ records: [FixtureRecord]) -> [DiskSample] {
        records.compactMap { if case .disk(let sample) = $0 { sample } else { nil } }
    }
}

let MB = 1024.0 * 1024
let GB = 1_000_000_000.0
