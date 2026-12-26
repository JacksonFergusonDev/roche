import Foundation
import SQLite3

public struct SQLiteError: Error, CustomStringConvertible, Sendable {
    public var code: Int32
    public var message: String
    public var description: String { "SQLite error \(code): \(message)" }
}

/// A small typed wrapper over the SDK's SQLite3. Not thread-safe: own it from one actor.
final class SQLiteDatabase {
    private(set) var handle: OpaquePointer?

    enum Access {
        case readWriteCreate, readWrite, readOnly
        /// Read only, for a file nothing is writing: SQLite takes it as it is, with no lock or `-shm` file.
        case immutable
    }

    init(path: String, access: Access = .readWriteCreate) throws {
        var path = path
        let mode: Int32
        switch access {
        case .readWriteCreate: mode = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        case .readWrite: mode = SQLITE_OPEN_READWRITE
        case .readOnly: mode = SQLITE_OPEN_READONLY
        case .immutable:
            mode = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
            path = URL(fileURLWithPath: path).absoluteString + "?immutable=1"
        }
        let flags = mode | SQLITE_OPEN_NOMUTEX
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        guard result == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw SQLiteError(code: result, message: message)
        }
        sqlite3_busy_timeout(handle, 2000)
    }

    deinit { sqlite3_close_v2(handle) }

    func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &error)
        if result != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            throw SQLiteError(code: result, message: message)
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw lastError(result) }
        return Statement(statement, database: self)
    }

    /// Runs `body` inside a transaction, rolling back if it throws.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    var userVersion: Int {
        get { (try? prepare("PRAGMA user_version").first { $0.int(0) }) ?? 0 }
    }

    func setUserVersion(_ version: Int) throws { try execute("PRAGMA user_version = \(version)") }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }
    var changes: Int { Int(sqlite3_changes(handle)) }

    func lastError(_ code: Int32) -> SQLiteError {
        SQLiteError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    /// Convenience: prepare, bind, run to completion.
    func run(_ sql: String, _ values: [SQLiteValue] = []) throws {
        let statement = try prepare(sql)
        try statement.bind(values)
        try statement.runToEnd()
    }
}

enum SQLiteValue {
    case int(Int64)
    case double(Double)
    case text(String)
    case null
}

extension SQLiteValue {
    static func int(_ value: Int) -> SQLiteValue { .int(Int64(value)) }
    static func uint(_ value: UInt64) -> SQLiteValue { .int(Int64(clamping: value)) }
    static func optionalText(_ value: String?) -> SQLiteValue { value.map(SQLiteValue.text) ?? .null }
}

final class Statement {
    private let pointer: OpaquePointer
    private unowned let database: SQLiteDatabase

    // SQLITE_TRANSIENT tells SQLite to copy bound text, since Swift strings are temporary.
    private static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    init(_ pointer: OpaquePointer, database: SQLiteDatabase) {
        self.pointer = pointer
        self.database = database
    }

    deinit { sqlite3_finalize(pointer) }

    func bind(_ values: [SQLiteValue]) throws {
        sqlite3_reset(pointer)
        sqlite3_clear_bindings(pointer)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .int(let int): result = sqlite3_bind_int64(pointer, index, int)
            case .double(let double): result = sqlite3_bind_double(pointer, index, double)
            case .text(let text): result = sqlite3_bind_text(pointer, index, text, -1, Self.transient)
            case .null: result = sqlite3_bind_null(pointer, index)
            }
            guard result == SQLITE_OK else { throw database.lastError(result) }
        }
    }

    /// Steps once. Returns true when a row is available.
    func step() throws -> Bool {
        let result = sqlite3_step(pointer)
        switch result {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw database.lastError(result)
        }
    }

    func runToEnd() throws {
        while try step() {}
        sqlite3_reset(pointer)
    }

    func rows<T>(_ transform: (Statement) throws -> T) throws -> [T] {
        var result: [T] = []
        while try step() { result.append(try transform(self)) }
        sqlite3_reset(pointer)
        return result
    }

    func first<T>(_ transform: (Statement) throws -> T) throws -> T? {
        defer { sqlite3_reset(pointer) }
        return try step() ? transform(self) : nil
    }

    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(pointer, column)) }
    func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(pointer, column) }
    func uint64(_ column: Int32) -> UInt64 { UInt64(clamping: sqlite3_column_int64(pointer, column)) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(pointer, column) }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(pointer, column) == SQLITE_NULL }
    func text(_ column: Int32) -> String {
        sqlite3_column_text(pointer, column).map { String(cString: $0) } ?? ""
    }
    func optionalText(_ column: Int32) -> String? { isNull(column) ? nil : text(column) }
}
