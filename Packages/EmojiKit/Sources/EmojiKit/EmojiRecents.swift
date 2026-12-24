import Foundation

/// Remembers which emoji were used, ranked by "frecency": every use adds one point, and points
/// halve every `halfLife` (a week by default), so something used five times last month ranks
/// below something used twice today, and a one-off from long ago drops away.
///
/// Stored as a small JSON file, `emoji-recents.json`, in the directory the caller passes in.
/// Writes are atomic. Thread-safe. Skin-tone forms of one emoji share an entry; the entry keeps
/// the most recently used form.
public final class EmojiRecents: @unchecked Sendable {
    public static let fileName = "emoji-recents.json"

    public let fileURL: URL
    public let halfLife: TimeInterval
    public let capacity: Int

    private struct Entry: Codable {
        var key: String
        var string: String
        var score: Double      // value at `lastUsed`
        var lastUsed: Date
    }

    private struct File: Codable {
        var version = 1
        var entries: [Entry]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    /// - Parameters:
    ///   - directory: Where to keep the file, e.g. the app's Application Support folder. It is
    ///     created if missing. A missing or unreadable file starts an empty history.
    ///   - halfLife: How fast old uses fade.
    ///   - capacity: How many emoji to keep.
    public init(directory: URL, halfLife: TimeInterval = 7 * 24 * 3600, capacity: Int = 100) {
        fileURL = directory.appendingPathComponent(Self.fileName)
        self.halfLife = halfLife
        self.capacity = capacity
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: fileURL), let file = try? decoder.decode(File.self, from: data) {
            for entry in file.entries { entries[entry.key] = entry }
        }
    }

    /// Records one use of `string` (an emoji, with any skin tone) at `date`, and saves.
    public func record(_ string: String, at date: Date = Date()) {
        let key = Self.key(for: string)
        guard !key.isEmpty else { return }
        lock.lock()
        var entry = entries[key] ?? Entry(key: key, string: string, score: 0, lastUsed: date)
        entry.score = decayed(entry, at: date) + 1
        entry.lastUsed = max(entry.lastUsed, date)
        entry.string = string
        entries[key] = entry
        if entries.count > capacity {
            let keep = ranked(at: date).prefix(capacity).map(\.key)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0, entries[$0]!) })
        }
        save()
        lock.unlock()
    }

    /// Records a use of a search result.
    public func record(_ match: EmojiMatch, at date: Date = Date()) {
        record(match.string, at: date)
    }

    /// Used emoji strings, best first, each in the form last used.
    public func items(at date: Date = Date(), limit: Int = .max) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return ranked(at: date).prefix(limit).map(\.string)
    }

    /// Forgets one emoji (any skin tone).
    public func remove(_ string: String) {
        lock.lock()
        entries[Self.key(for: string)] = nil
        save()
        lock.unlock()
    }

    /// Forgets everything and deletes the file.
    public func clear() {
        lock.lock()
        entries = [:]
        lock.unlock()
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: Private

    /// Skin-tone forms share a key: modifiers and U+FE0F are removed.
    static func key(for string: String) -> String {
        String(String.UnicodeScalarView(string.unicodeScalars.filter {
            !(0x1F3FB ... 0x1F3FF).contains($0.value) && $0.value != 0xFE0F
        }))
    }

    private func decayed(_ entry: Entry, at date: Date) -> Double {
        let age = max(0, date.timeIntervalSince(entry.lastUsed))
        return entry.score * pow(0.5, age / halfLife)
    }

    private func ranked(at date: Date) -> [Entry] {
        entries.values
            .map { ($0, decayed($0, at: date)) }
            .sorted { a, b in a.1 != b.1 ? a.1 > b.1 : a.0.lastUsed > b.0.lastUsed }
            .map(\.0)
    }

    /// Called with the lock held, so saves land in order.
    private func save() {
        let file = File(entries: entries.values.sorted { $0.key < $1.key })
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(file).write(to: fileURL, options: .atomic)
        } catch {
            // Recents are a convenience; a failed save must never break inserting an emoji.
        }
    }
}
