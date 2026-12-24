import Foundation
import SQLite3

/// A clip read from the pasteboard and ready to store.
struct PreparedClip {
    var kind: ClipboardItemKind
    var hash: String
    var text: String?
    var rtf: Data?
    var filePaths: [String] = []
    var image: PreparedImage?
    var preview: String
    var searchText: String
    var source: SourceApp
    var byteSize: Int
}

struct PreparedImage {
    var png: Data
    var thumbnail: Data?
    var width: Int
    var height: Int
}

/// SQLite-backed history. Thread-safe: every method takes an internal lock, and each holds it
/// only for one short database operation (image encoding and image file writes happen before,
/// outside the lock).
final class ClipboardStore: @unchecked Sendable {
    static let databaseName = "clipboard.sqlite"
    static let imagesFolderName = "images"
    /// Only this many characters of an item are searched, so search time stays bounded.
    static let searchTextLimit = 8_192

    let directory: URL
    let imagesDirectory: URL
    private let db: SQLiteDatabase
    private let lock = NSLock()
    private let fileManager = FileManager.default

    init(directory: URL) throws {
        self.directory = directory
        self.imagesDirectory = directory.appendingPathComponent(Self.imagesFolderName, isDirectory: true)
        let fm = FileManager.default
        do {
            for dir in [directory, imagesDirectory] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            }
        } catch {
            throw ClipboardError.storage("cannot create \(directory.path): \(error.localizedDescription)")
        }
        let dbPath = directory.appendingPathComponent(Self.databaseName).path
        do {
            db = try Self.openDatabase(path: dbPath)
        } catch is CorruptDatabase {
            // A damaged database would otherwise fail on every launch and disable history for
            // good. Its content can't be read anyway, so delete it (and its log files) and start
            // over. Image files it referenced become orphans and are removed below.
            Self.removeDatabaseFiles(path: dbPath)
            do {
                db = try Self.openDatabase(path: dbPath)
            } catch is CorruptDatabase {
                throw ClipboardError.database("clipboard.sqlite is damaged and could not be recreated")
            }
        }
        removeOrphanedFiles()
    }

    /// Schema version this code writes. Older databases (0 = empty) are set up; newer ones are refused.
    static let schemaVersion = 1

    /// Thrown by ``openDatabase(path:)`` when SQLite reports the file is not a database or is corrupt.
    private struct CorruptDatabase: Error {}

    private static func openDatabase(path dbPath: String) throws -> SQLiteDatabase {
        let fm = FileManager.default
        // Create the file first with owner-only permissions; SQLite gives its -wal and -shm
        // files the same mode as the database file.
        if !fm.fileExists(atPath: dbPath) {
            fm.createFile(atPath: dbPath, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbPath)
        let db = try SQLiteDatabase(path: dbPath)

        /// Runs `body`; turns SQLITE_NOTADB / SQLITE_CORRUPT into ``CorruptDatabase``.
        func classified<T>(_ body: () throws -> T) throws -> T {
            do {
                return try body()
            } catch {
                let code = db.primaryErrorCode
                db.close()
                if code == SQLITE_NOTADB || code == SQLITE_CORRUPT { throw CorruptDatabase() }
                throw error
            }
        }

        let version: Int = try classified {
            try db.execute("""
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = NORMAL;
                PRAGMA secure_delete = ON;
                PRAGMA temp_store = MEMORY;
                PRAGMA mmap_size = 67108864;
                """)
            return try db.withStatement("PRAGMA user_version") { stmt in try stmt.step() ? Int(stmt.int(0)) : 0 }
        }
        guard version <= schemaVersion else {
            db.close()
            throw ClipboardError.database(
                "clipboard.sqlite has schema version \(version), but this version of OruCommand understands only " +
                "version \(schemaVersion) or older. It was written by a newer OruCommand; the file was left untouched.")
        }
        if version == 0 {
            try classified {
                try db.transaction {
                    try db.execute("""
                        CREATE TABLE IF NOT EXISTS items (
                            -- Small row fields first and large text last, so listing rows never has to
                            -- follow SQLite overflow pages.
                            id INTEGER PRIMARY KEY AUTOINCREMENT,
                            hash TEXT NOT NULL UNIQUE,
                            kind INTEGER NOT NULL,
                            pinned INTEGER NOT NULL DEFAULT 0,
                            first_copied_at REAL NOT NULL,
                            last_copied_at REAL NOT NULL,
                            source_bundle TEXT,
                            source_name TEXT,
                            preview TEXT NOT NULL,
                            thumb_file TEXT,
                            image_file TEXT,
                            image_width INTEGER NOT NULL DEFAULT 0,
                            image_height INTEGER NOT NULL DEFAULT 0,
                            byte_size INTEGER NOT NULL DEFAULT 0,
                            file_paths TEXT,
                            search_text TEXT NOT NULL,
                            text TEXT,
                            rtf BLOB
                        );
                        CREATE INDEX IF NOT EXISTS items_recent ON items (last_copied_at DESC);
                        PRAGMA user_version = \(schemaVersion);
                        """)
                }
            }
        }
        return db
    }

    private static func removeDatabaseFiles(path dbPath: String) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
    }

    deinit { db.close() }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Writing

    func existingID(hash: String) -> ClipboardItemID? {
        locked {
            try? db.withStatement("SELECT id FROM items WHERE hash = ?", [.text(hash)]) { stmt in
                try stmt.step() ? stmt.int(0) : nil
            }
        }
    }

    /// Moves an item to the top. Optionally records a new source app.
    @discardableResult
    func touch(id: ClipboardItemID, at date: Date, source: SourceApp? = nil) throws -> Bool {
        try locked {
            if let source {
                try db.run("UPDATE items SET last_copied_at = ?, source_bundle = ?, source_name = ? WHERE id = ?",
                           [.double(date.timeIntervalSince1970), .optionalText(source.bundleID),
                            .optionalText(source.name), .int(id)])
            } else {
                try db.run("UPDATE items SET last_copied_at = ? WHERE id = ?",
                           [.double(date.timeIntervalSince1970), .int(id)])
            }
            return db.changes > 0
        }
    }

    /// Inserts a clip, or moves the existing item with the same content to the top.
    ///
    /// Image files are written before the lock is taken (to a temporary name, then renamed), so
    /// a large write never stalls a search. `shouldInsert` is evaluated under the lock just
    /// before inserting; when it returns false nothing is stored and nil is returned.
    func insert(_ clip: PreparedClip, at date: Date,
                shouldInsert: () -> Bool = { true }) throws -> (id: ClipboardItemID, isNew: Bool)? {
        var imageFile: String?
        var thumbFile: String?
        // Files this call created; removed again if the clip is not inserted.
        var created: [String] = []
        if let image = clip.image {
            do {
                imageFile = "\(clip.hash).png"
                if try placeFile(image.png, name: imageFile!) { created.append(imageFile!) }
                if let thumb = image.thumbnail {
                    thumbFile = "\(clip.hash)-thumb.png"
                    if try placeFile(thumb, name: thumbFile!) { created.append(thumbFile!) }
                }
            } catch {
                created.forEach(removeFile)
                throw error
            }
        }
        return try locked {
            guard shouldInsert() else {
                created.forEach(removeFile)
                return nil
            }
            let time = date.timeIntervalSince1970
            if let existing = try db.withStatement("SELECT id FROM items WHERE hash = ?", [.text(clip.hash)], { stmt in
                try stmt.step() ? stmt.int(0) : nil
            }) {
                // File names derive from the hash, so any files written above are the existing
                // item's own files; they stay.
                try db.run("UPDATE items SET last_copied_at = ?, source_bundle = ?, source_name = ? WHERE id = ?",
                           [.double(time), .optionalText(clip.source.bundleID), .optionalText(clip.source.name),
                            .int(existing)])
                return (existing, false)
            }
            do {
                try db.run("""
                    INSERT INTO items (hash, kind, text, rtf, file_paths, image_file, thumb_file, image_width,
                        image_height, preview, search_text, source_bundle, source_name, first_copied_at,
                        last_copied_at, pinned, byte_size)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """, [
                        .text(clip.hash), .int(Int64(clip.kind.rawValue)), .optionalText(clip.text),
                        .optionalBlob(clip.rtf),
                        clip.filePaths.isEmpty ? .null : .text(clip.filePaths.joined(separator: "\n")),
                        .optionalText(imageFile), .optionalText(thumbFile),
                        .int(Int64(clip.image?.width ?? 0)), .int(Int64(clip.image?.height ?? 0)),
                        .text(clip.preview), .text(clip.searchText),
                        .optionalText(clip.source.bundleID), .optionalText(clip.source.name),
                        .double(time), .double(time), .int(Int64(clip.byteSize)),
                    ])
            } catch {
                created.forEach(removeFile)
                throw error
            }
            return (db.lastInsertRowID, true)
        }
    }

    @discardableResult
    func setPinned(id: ClipboardItemID, _ pinned: Bool) throws -> Bool {
        try locked {
            try db.run("UPDATE items SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), .int(id)])
            return db.changes > 0
        }
    }

    @discardableResult
    func delete(id: ClipboardItemID) throws -> Bool {
        try locked {
            let (removed, files) = try db.transaction { try deleteRows(where: "id = ?", [.int(id)]) }
            // Only after the commit: if it had failed, the rows would still need their files.
            files.forEach(removeFile)
            checkpoint()
            return removed > 0
        }
    }

    /// Deletes everything (or everything unpinned). Returns the number of items removed.
    @discardableResult
    func clear(includingPinned: Bool) throws -> Int {
        try locked {
            let (removed, files) = try db.transaction { try deleteRows(where: includingPinned ? "1" : "pinned = 0", []) }
            files.forEach(removeFile)
            if includingPinned {
                // Also wipe any stray files, and give freed pages back to the file system.
                if let names = try? fileManager.contentsOfDirectory(atPath: imagesDirectory.path) {
                    names.forEach(removeFile)
                }
                try? db.execute("VACUUM")
            }
            checkpoint()
            return removed
        }
    }

    /// Removes unpinned items beyond `maxItems` or older than `maxAge`. Returns the number removed.
    @discardableResult
    func prune(maxItems: Int, maxAge: TimeInterval?, now: Date) throws -> Int {
        try locked {
            var removed = 0
            var files: [String] = []
            try db.transaction {
                if let maxAge {
                    let (count, names) = try deleteRows(where: "pinned = 0 AND last_copied_at < ?",
                                                        [.double(now.timeIntervalSince1970 - maxAge)])
                    removed += count
                    files += names
                }
                let (count, names) = try deleteRows(where: """
                    id IN (SELECT id FROM items WHERE pinned = 0
                           ORDER BY last_copied_at DESC, id DESC LIMIT -1 OFFSET ?)
                    """, [.int(Int64(max(0, maxItems)))])
                removed += count
                files += names
            }
            // Only after the commit: if it had failed, the rows would still need their files.
            files.forEach(removeFile)
            if removed > 0 { checkpoint() }
            return removed
        }
    }

    /// Deletes matching rows and returns how many, plus the image files they referenced. The
    /// caller deletes those files once the surrounding transaction has committed. Must be called
    /// with the lock held.
    private func deleteRows(where condition: String, _ bindings: [SQLValue]) throws -> (count: Int, files: [String]) {
        var files: [String] = []
        try db.withStatement("SELECT image_file, thumb_file FROM items WHERE \(condition)", bindings) { stmt in
            while try stmt.step() {
                if let f = stmt.text(0) { files.append(f) }
                if let f = stmt.text(1) { files.append(f) }
            }
        }
        try db.run("DELETE FROM items WHERE \(condition)", bindings)
        return (db.changes, files)
    }

    /// Folds the write-ahead log back into the database so deleted content does not linger in it.
    private func checkpoint() {
        try? db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: Reading

    static let rowColumns = "id, kind, preview, source_bundle, source_name, last_copied_at, pinned, thumb_file"

    private func row(from stmt: Statement) -> ClipboardRow {
        ClipboardRow(
            id: stmt.int(0),
            kind: ClipboardItemKind(rawValue: Int(stmt.int(1))) ?? .text,
            preview: stmt.text(2) ?? "",
            sourceApp: SourceApp(bundleID: stmt.text(3), name: stmt.text(4)),
            copiedAt: Date(timeIntervalSince1970: stmt.double(5)),
            isPinned: stmt.int(6) != 0,
            thumbnailURL: stmt.text(7).map { imagesDirectory.appendingPathComponent($0) }
        )
    }

    func rows(matching query: ClipboardQuery) throws -> [ClipboardRow] {
        let tokens = Self.searchTokens(query.text)
        var sql = "SELECT \(Self.rowColumns) FROM items WHERE 1"
        var bindings: [SQLValue] = []
        if let kinds = query.kinds {
            if kinds.isEmpty { return [] }
            sql += " AND kind IN (\(kinds.map { String($0.rawValue) }.sorted().joined(separator: ",")))"
        }
        if query.pinnedOnly { sql += " AND pinned = 1" }
        for token in tokens {
            sql += " AND instr(search_text, ?) > 0"
            bindings.append(.text(token))
        }
        sql += query.pinnedFirst ? " ORDER BY pinned DESC, last_copied_at DESC, id DESC" : " ORDER BY last_copied_at DESC, id DESC"
        sql += " LIMIT ?"
        bindings.append(.int(Int64(max(0, query.limit))))
        return try locked {
            try db.withStatement(sql, bindings) { stmt in
                var rows: [ClipboardRow] = []
                rows.reserveCapacity(min(query.limit, 512))
                while try stmt.step() { rows.append(row(from: stmt)) }
                return rows
            }
        }
    }

    func item(id: ClipboardItemID) throws -> ClipboardItem? {
        try locked {
            try db.withStatement("""
                SELECT \(Self.rowColumns), text, rtf, file_paths, image_file, image_width, image_height,
                       first_copied_at
                FROM items WHERE id = ?
                """, [.int(id)]) { stmt -> ClipboardItem? in
                guard try stmt.step() else { return nil }
                let row = row(from: stmt)
                let content: ClipboardContent
                switch row.kind {
                case .text: content = .text(stmt.text(8) ?? "", rtf: stmt.blob(9))
                case .link: content = .link(stmt.text(8) ?? "")
                case .file:
                    let paths = (stmt.text(10) ?? "").split(separator: "\n").map(String.init)
                    content = .files(paths.map { URL(fileURLWithPath: $0) })
                case .image:
                    content = .image(
                        fileURL: imagesDirectory.appendingPathComponent(stmt.text(11) ?? ""),
                        pixelWidth: Int(stmt.int(12)), pixelHeight: Int(stmt.int(13)))
                }
                return ClipboardItem(row: row, content: content,
                                     firstCopiedAt: Date(timeIntervalSince1970: stmt.double(14)))
            }
        }
    }

    func count(pinnedOnly: Bool = false) throws -> Int {
        try locked {
            try db.withStatement(pinnedOnly ? "SELECT count(*) FROM items WHERE pinned = 1" : "SELECT count(*) FROM items") { stmt in
                try stmt.step() ? Int(stmt.int(0)) : 0
            }
        }
    }

    // MARK: Search text

    static func normalize(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func searchTokens(_ text: String) -> [String] {
        let tokens = normalize(text).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // Drop duplicates and words contained in another word; they cannot change the result.
        var kept: [String] = []
        for token in tokens.sorted(by: { $0.count > $1.count }) where !kept.contains(where: { $0.contains(token) }) {
            kept.append(token)
        }
        return Array(kept.prefix(8))
    }

    static func searchText(for text: String) -> String {
        normalize(String(text.prefix(searchTextLimit)))
    }

    // MARK: Files

    /// Writes `data` as `name` in the images folder, via a temporary file and an exclusive
    /// rename, so a half-written file never appears under its final name. Returns false (and
    /// writes nothing) if the file already exists. Safe to call without the lock.
    private func placeFile(_ data: Data, name: String) throws -> Bool {
        let final = imagesDirectory.appendingPathComponent(name).path
        if fileManager.fileExists(atPath: final) { return false }
        let temp = imagesDirectory.appendingPathComponent(".tmp-\(UUID().uuidString)").path
        guard fileManager.createFile(atPath: temp, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw ClipboardError.storage("cannot write \(name)")
        }
        if renamex_np(temp, final, UInt32(RENAME_EXCL)) == 0 { return true }
        let err = errno
        try? fileManager.removeItem(atPath: temp)
        if err == EEXIST { return false }
        throw ClipboardError.storage("cannot write \(name): \(String(cString: strerror(err)))")
    }

    private func removeFile(_ name: String) {
        try? fileManager.removeItem(at: imagesDirectory.appendingPathComponent(name))
    }

    private func removeOrphanedFiles() {
        guard let names = try? fileManager.contentsOfDirectory(atPath: imagesDirectory.path), !names.isEmpty else { return }
        var referenced = Set<String>()
        try? db.withStatement("SELECT image_file, thumb_file FROM items WHERE image_file IS NOT NULL") { stmt in
            while try stmt.step() {
                if let f = stmt.text(0) { referenced.insert(f) }
                if let f = stmt.text(1) { referenced.insert(f) }
            }
        }
        for name in names where !referenced.contains(name) { removeFile(name) }
    }
}
