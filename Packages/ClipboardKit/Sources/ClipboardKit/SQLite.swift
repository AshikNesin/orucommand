import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal SQLite wrapper. Not thread-safe; ``ClipboardStore`` serialises access.
final class SQLiteDatabase {
    private(set) var handle: OpaquePointer?
    private var statementCache: [String: OpaquePointer] = [:]

    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let db { sqlite3_close(db) }
            throw ClipboardError.database("open: \(message)")
        }
        handle = db
        sqlite3_busy_timeout(db, 2000)
    }

    deinit { close() }

    func close() {
        for (_, stmt) in statementCache { sqlite3_finalize(stmt) }
        statementCache.removeAll()
        if let handle { sqlite3_close_v2(handle) }
        handle = nil
    }

    var errorMessage: String {
        handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed"
    }

    func execute(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? errorMessage
            sqlite3_free(err)
            throw ClipboardError.database(message)
        }
    }

    /// Prepares (and caches) a statement, binds values, runs `body` with it, then resets it.
    @discardableResult
    func withStatement<T>(_ sql: String, _ bindings: [SQLValue] = [], _ body: (Statement) throws -> T) throws -> T {
        let stmt: OpaquePointer
        if let cached = statementCache[sql] {
            stmt = cached
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &prepared, nil) == SQLITE_OK,
                  let prepared
            else { throw ClipboardError.database("prepare: \(errorMessage)") }
            statementCache[sql] = prepared
            stmt = prepared
        }
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        for (index, value) in bindings.enumerated() {
            let i = Int32(index + 1)
            let rc: Int32
            switch value {
            case .null: rc = sqlite3_bind_null(stmt, i)
            case .int(let v): rc = sqlite3_bind_int64(stmt, i, v)
            case .double(let v): rc = sqlite3_bind_double(stmt, i, v)
            case .text(let v):
                // Explicit byte length, so text containing NUL is stored whole.
                var copy = v
                rc = copy.withUTF8 { buffer in
                    // A zero-length buffer may have no base address, which SQLite would bind as NULL.
                    guard let base = buffer.baseAddress, buffer.count > 0 else {
                        return sqlite3_bind_text(stmt, i, "", 0, SQLITE_TRANSIENT)
                    }
                    return base.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                        sqlite3_bind_text(stmt, i, $0, Int32(buffer.count), SQLITE_TRANSIENT)
                    }
                }
            case .blob(let v):
                rc = v.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(stmt, i, buffer.baseAddress, Int32(buffer.count), SQLITE_TRANSIENT)
                }
            }
            guard rc == SQLITE_OK else { throw ClipboardError.database("bind: \(errorMessage)") }
        }
        return try body(Statement(stmt: stmt, db: self))
    }

    /// Runs a statement that returns no rows.
    func run(_ sql: String, _ bindings: [SQLValue] = []) throws {
        try withStatement(sql, bindings) { stmt in
            while try stmt.step() {}
        }
    }

    /// Primary result code of the most recent failed call (for example `SQLITE_NOTADB`).
    var primaryErrorCode: Int32 { handle.map { sqlite3_errcode($0) & 0xff } ?? SQLITE_MISUSE }

    var changes: Int { Int(sqlite3_changes(handle)) }
    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

enum SQLValue {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    static func optionalText(_ s: String?) -> SQLValue { s.map { .text($0) } ?? .null }
    static func optionalBlob(_ d: Data?) -> SQLValue { d.map { .blob($0) } ?? .null }
}

struct Statement {
    let stmt: OpaquePointer
    unowned let db: SQLiteDatabase

    /// Advances to the next row. Returns false when done.
    func step() throws -> Bool {
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw ClipboardError.database("step: \(db.errorMessage)")
        }
    }

    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(stmt, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(stmt, column) }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(stmt, column) == SQLITE_NULL }

    func text(_ column: Int32) -> String? {
        // sqlite3_column_text must come before sqlite3_column_bytes. Reading by length keeps NULs.
        guard let bytes = sqlite3_column_text(stmt, column) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    func blob(_ column: Int32) -> Data? {
        guard !isNull(column) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, column))
        guard count > 0, let bytes = sqlite3_column_blob(stmt, column) else { return Data() }
        return Data(bytes: bytes, count: count)
    }
}
