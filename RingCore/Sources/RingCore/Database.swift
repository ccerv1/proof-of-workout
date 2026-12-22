import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public struct DatabaseError: LocalizedError {
    public let message: String
    public var errorDescription: String? { "History database: \(message)" }
}

/// Minimal SQLite wrapper. Not thread-safe; `HistoryStore` serializes access.
final class Database {
    enum Value {
        case int(Int64), real(Double), text(String), blob([UInt8]), null
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
    }

    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        guard sqlite3_open(path, &handle) == SQLITE_OK else {
            let error = failure()
            sqlite3_close(handle)
            throw error
        }
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(handle)
    }

    private func failure() -> DatabaseError {
        DatabaseError(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open")
    }

    /// Runs one or more statements without parameters.
    func script(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    @discardableResult
    func run<T>(_ sql: String, _ values: [Value] = [], map: (Row) throws -> T) throws -> [T] {
        let statement: OpaquePointer
        if let cached = statements[sql] {
            statement = cached
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
                throw failure()
            }
            statements[sql] = prepared
            statement = prepared
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let status: Int32
            switch value {
            case .int(let v): status = sqlite3_bind_int64(statement, position, v)
            case .real(let v): status = sqlite3_bind_double(statement, position, v)
            case .text(let v): status = sqlite3_bind_text(statement, position, v, -1, Self.transient)
            // A null pointer would bind NULL, and an empty body is still a body.
            case .blob(let v) where v.isEmpty: status = sqlite3_bind_zeroblob(statement, position, 0)
            case .blob(let v): status = sqlite3_bind_blob(statement, position, v, Int32(v.count), Self.transient)
            case .null: status = sqlite3_bind_null(statement, position)
            }
            guard status == SQLITE_OK else { throw failure() }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try map(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    func run(_ sql: String, _ values: [Value] = []) throws {
        try run(sql, values) { _ in }
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try script("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try script("COMMIT")
            return result
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }
}
