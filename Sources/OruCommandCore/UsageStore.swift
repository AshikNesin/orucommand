import Foundation
import SQLite3

/// Keeps `UsageHistory` in a small SQLite file. The whole table is read once at start, so
/// ranking never waits on the disk; picks are written on a background queue.
public final class UsageStore {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "io.nesin.OruCommand.usage", qos: .utility)
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens (or creates) the database in `directory`, readable only by the user.
    public init?(directory: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        let path = directory.appendingPathComponent("usage.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        chmod(path, 0o600)
        let schema = """
            CREATE TABLE IF NOT EXISTS usage (
                query TEXT NOT NULL, item TEXT NOT NULL, score REAL NOT NULL, last REAL NOT NULL,
                PRIMARY KEY (query, item)
            ) WITHOUT ROWID;
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
    }

    deinit { queue.sync { _ = sqlite3_close(db) } }

    public func load() -> UsageHistory {
        var history = UsageHistory()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT query, item, score, last FROM usage", -1, &statement, nil) == SQLITE_OK else {
            return history
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let query = sqlite3_column_text(statement, 0), let item = sqlite3_column_text(statement, 1) else { continue }
            history.load(query: String(cString: query), item: String(cString: item),
                         entry: .init(score: sqlite3_column_double(statement, 2), last: sqlite3_column_double(statement, 3)))
        }
        return history
    }

    public func save(_ rows: [(query: String, item: String, entry: UsageHistory.Entry)]) {
        queue.async { [self] in
            var statement: OpaquePointer?
            let sql = "INSERT INTO usage (query, item, score, last) VALUES (?, ?, ?, ?) "
                + "ON CONFLICT (query, item) DO UPDATE SET score = excluded.score, last = excluded.last"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            for row in rows {
                sqlite3_bind_text(statement, 1, row.query, -1, UsageStore.transient)
                sqlite3_bind_text(statement, 2, row.item, -1, UsageStore.transient)
                sqlite3_bind_double(statement, 3, row.entry.score)
                sqlite3_bind_double(statement, 4, row.entry.last)
                sqlite3_step(statement)
                sqlite3_reset(statement)
            }
        }
    }

    public func remove(_ rows: [(query: String, item: String)]) {
        guard !rows.isEmpty else { return }
        queue.async { [self] in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM usage WHERE query = ? AND item = ?", -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            for row in rows {
                sqlite3_bind_text(statement, 1, row.query, -1, UsageStore.transient)
                sqlite3_bind_text(statement, 2, row.item, -1, UsageStore.transient)
                sqlite3_step(statement)
                sqlite3_reset(statement)
            }
        }
    }

    public func removeAll(item: String) {
        queue.async { [self] in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM usage WHERE item = ?", -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, item, -1, UsageStore.transient)
            sqlite3_step(statement)
        }
    }

    /// Waits for pending writes. For tests and for quitting.
    public func flush() { queue.sync {} }
}
