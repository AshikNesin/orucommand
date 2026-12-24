import Foundation

/// The loaded emoji data set and its search. Immutable and thread-safe after loading; load it
/// once (it takes about a millisecond) and keep it.
public final class EmojiIndex: @unchecked Sendable {
    let store: EmojiStore
    let maxVersion: UInt16
    /// Indices of the records this system can draw, in keyboard order.
    let visible: [Int32]

    /// Unicode emoji version of the bundled data, e.g. "18.0".
    public var unicodeVersion: String { store.unicodeVersion }
    /// CLDR version the names and keywords come from, e.g. "49.1".
    public var cldrVersion: String { store.cldrVersion }
    /// Newest emoji version this index offers (after the availability filter).
    public var availableVersion: EmojiVersion {
        EmojiVersion(encoded: min(maxVersion, store.records.lazy.map(\.version).max() ?? 0))
    }
    /// Groups in keyboard order. Some may be empty after filtering.
    public let groups: [EmojiGroup]
    /// Number of emoji offered (after the availability filter), not counting skin-tone variants.
    public var count: Int { visible.count }

    /// Loads the data set bundled with EmojiKit.
    public static func bundled(availability: EmojiAvailability = .system) throws -> EmojiIndex {
        guard let url = bundledDataURL else { throw EmojiDataError.missingResource }
        return try EmojiIndex(contentsOf: url, availability: availability)
    }

    /// Location of the bundled `emoji.tsv`. An app that copies the file elsewhere can load it
    /// with `init(contentsOf:)` instead.
    ///
    /// Looks for SwiftPM's `EmojiKit_EmojiKit.bundle` in the app's Resources folder, next to the
    /// executable, and inside a framework. It checks paths directly instead of using
    /// `Bundle.module`, which costs a few milliseconds and traps if the bundle is missing.
    public static var bundledDataURL: URL? { bundledDataURLCache }

    private static let bundledDataURLCache: URL? = {
        final class Finder {}
        let bundleName = "EmojiKit_EmojiKit.bundle"
        let main = Bundle.main
        let framework = Bundle(for: Finder.self)
        var roots = [main.resourceURL, main.bundleURL, main.executableURL?.deletingLastPathComponent(),
                     framework.resourceURL, framework.bundleURL.deletingLastPathComponent()]
        // Set by `swift test` and Xcode for package tests.
        if let override = ProcessInfo.processInfo.environment["PACKAGE_RESOURCE_BUNDLE_PATH"] {
            roots.insert(URL(fileURLWithPath: override).deletingLastPathComponent(), at: 0)
        }
        for case let root? in roots {
            for inner in ["Contents/Resources/emoji.tsv", "emoji.tsv"] {
                let url = root.appendingPathComponent(bundleName).appendingPathComponent(inner)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }()

    public convenience init(contentsOf url: URL, availability: EmojiAvailability = .system) throws {
        let data: Data
        do { data = try Data(contentsOf: url, options: .alwaysMapped) } catch { throw EmojiDataError.unreadable(url, error) }
        try self.init(data: data, availability: availability)
    }

    public init(data: Data, availability: EmojiAvailability = .system) throws {
        let store = try EmojiStore(data: data)
        let maxVersion: UInt16
        switch availability {
        case .all: maxVersion = .max
        case let .upTo(version): maxVersion = version.encoded
        case .system: maxVersion = SystemEmojiSupport.maxVersion(for: store).encoded
        case let .systemCached(directory): maxVersion = SystemEmojiSupport.maxVersion(for: store, cacheDirectory: directory).encoded
        }
        self.store = store
        self.maxVersion = maxVersion
        groups = store.groupNames.enumerated().map { EmojiGroup(id: $0.offset, name: $0.element) }
        var visible: [Int32] = []
        visible.reserveCapacity(store.records.count)
        for (i, record) in store.records.enumerated() where record.version <= maxVersion {
            visible.append(Int32(i))
        }
        self.visible = visible
    }

    // MARK: Listing

    /// Every offered emoji in standard keyboard order.
    public var allEmoji: [Emoji] { visible.map { emoji(Int($0)) } }

    /// The empty-query listing: every offered emoji in keyboard order, split into groups, with
    /// the skin tone applied. Empty groups are left out.
    public func sections(skinTone: SkinTone = .none) -> [EmojiSection] {
        var buckets = [[EmojiMatch]](repeating: [], count: groups.count)
        for i in visible {
            let e = emoji(Int(i))
            buckets[Int(store.subgroupGroup[Int(e.record.subgroup)])].append(match(e, skinTone))
        }
        return zip(groups, buckets).compactMap { $1.isEmpty ? nil : EmojiSection(group: $0, matches: $1) }
    }

    /// Finds the emoji for a string: a base emoji, any of its skin-tone forms, or a minimally
    /// qualified form without U+FE0F.
    public func emoji(for string: String) -> Emoji? {
        let key = String(String.UnicodeScalarView(string.unicodeScalars.filter { $0.value != 0xFE0F }))
        guard let id = lookupTable()[key], store.records[Int(id)].version <= maxVersion else { return nil }
        return emoji(Int(id))
    }

    /// String → record, including every skin-tone variant. Built on first use (~1 ms).
    private var lookup: [String: Int32]?
    private let lookupLock = NSLock()

    private func lookupTable() -> [String: Int32] {
        lookupLock.lock()
        defer { lookupLock.unlock() }
        if let lookup { return lookup }
        var map: [String: Int32] = [:]
        map.reserveCapacity(store.records.count * 2 + 2048)
        func key(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value != 0xFE0F })) }
        for (i, record) in store.records.enumerated() {
            map[key(store.string(record.character))] = Int32(i)
            for v in store.variants(of: record) { map[key(v.string)] = Int32(i) }
        }
        lookup = map
        return map
    }

    func emoji(_ id: Int) -> Emoji { Emoji(store: store, maxVersion: maxVersion, id: id) }
    func match(_ e: Emoji, _ tone: SkinTone) -> EmojiMatch {
        EmojiMatch(emoji: e, string: tone == .none || e.record.variants.count == 0 ? e.character : e.string(skinTone: tone))
    }

    // MARK: Search

    /// Searches names, keywords and aliases.
    ///
    /// Ranking, best first: the whole query equals the name; equals a curated alias ("lol",
    /// "+1", "ok"); is a prefix of the name; then every word of the query matches the start of
    /// a word in the name; then keywords; then substrings. Every query word must match
    /// somewhere. Ties go to the shorter name, then keyboard order. A query of whitespace
    /// returns everything in keyboard order; a pasted emoji finds itself.
    public func search(_ query: String, skinTone: SkinTone = .none, limit: Int = .max) -> [EmojiMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Array(visible.prefix(limit).map { match(emoji(Int($0)), skinTone) })
        }
        let normalized = SearchText.normalize(trimmed)
        if normalized.isEmpty || trimmed.unicodeScalars.contains(where: { $0.value >= 0x203C && $0.properties.isEmoji }) {
            if let found = emoji(for: trimmed) { return [EmojiMatch(emoji: found, string: found.character == trimmed ? match(found, skinTone).string : trimmed)] }
            if normalized.isEmpty { return [] }
        }
        guard limit > 0 else { return [] }

        let queryBytes = Array(normalized.utf8)
        let tokens = normalized.split(separator: " ").map { Array($0.utf8) }
        var scored: [(score: Int32, nameLength: UInt32, id: Int32)] = []
        store.withBytes { buffer in
            let scorer = Scorer(buffer: buffer)
            for id in visible {
                let record = store.records[Int(id)]
                let score = scorer.score(record: record, query: queryBytes, tokens: tokens)
                if score > 0 { scored.append((Int32(score), record.searchName.count, id)) }
            }
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.nameLength != b.nameLength { return a.nameLength < b.nameLength }
            return a.id < b.id
        }
        return scored.prefix(limit).map { match(emoji(Int($0.id)), skinTone) }
    }

    // MARK: Recents

    /// Recently used emoji, best first, as matches. The preferred skin tone is applied, except
    /// to strings recorded with mixed tones (such as a two-tone handshake), which are kept.
    /// Entries this system can't draw, or that aren't in the data, are skipped.
    public func recentEmoji(from recents: EmojiRecents, skinTone: SkinTone = .none, limit: Int = 24) -> [EmojiMatch] {
        var result: [EmojiMatch] = []
        for string in recents.items() where result.count < limit {
            guard let found = emoji(for: string) else { continue }
            let tones = Set(string.unicodeScalars.compactMap { (0x1F3FB ... 0x1F3FF).contains($0.value) ? $0.value : nil })
            result.append(tones.count > 1 ? EmojiMatch(emoji: found, string: string) : match(found, skinTone))
        }
        return result
    }
}

/// Scores one record against a normalised query, working directly on the data bytes.
private struct Scorer {
    let buffer: UnsafeBufferPointer<UInt8>

    static let space = UInt8(ascii: " ")
    static let bar = UInt8(ascii: "|")

    func score(record: Record, query: [UInt8], tokens: [[UInt8]]) -> Int {
        let name = record.searchName
        if equals(name, query) { return 1000 }
        if listContains(record.aliases, query) { return 950 }
        if hasPrefix(name, query) { return 900 }
        var total = 0
        for token in tokens {
            let s = tokenScore(record, token)
            if s == 0 { return 0 }
            total += s
        }
        return total / tokens.count
    }

    private func tokenScore(_ record: Record, _ token: [UInt8]) -> Int {
        var best = 0
        // Name words.
        switch wordMatch(record.searchName, token, separator: Scorer.space) {
        case .exact(let first): best = first ? 320 : 300
        case .prefix(let first): best = first ? 270 : 250
        case .none: break
        }
        if best >= 300 { return best }
        best = max(best, listScore(record.aliases, token, exact: 280, prefix: 230, wordPrefix: 200))
        if best >= 280 { return best }
        best = max(best, listScore(record.keywords, token, exact: 220, prefix: 180, wordPrefix: 150))
        if best > 0 || token.count < 3 { return best }
        if contains(record.searchName, token) { return 80 }
        if contains(record.keywords, token) { return 40 }
        return 0
    }

    private enum WordMatch { case exact(first: Bool), prefix(first: Bool), none }

    /// Best match of the token against the start of a word in a space-separated field.
    private func wordMatch(_ field: Field, _ token: [UInt8], separator: UInt8) -> WordMatch {
        let start = Int(field.start), end = start + Int(field.count)
        var best = WordMatch.none
        var i = start
        while i < end {
            if matchesAt(i, end, token) {
                let after = i + token.count
                let first = i == start
                if after == end || buffer[after] == separator { return .exact(first: first) }
                if case .none = best { best = .prefix(first: first) }
            }
            while i < end, buffer[i] != separator { i += 1 }
            i += 1
        }
        return best
    }

    /// Scores the token against a `|`-separated list of phrases.
    private func listScore(_ field: Field, _ token: [UInt8], exact: Int, prefix: Int, wordPrefix: Int) -> Int {
        let start = Int(field.start), end = start + Int(field.count)
        var best = 0
        var itemStart = start
        while itemStart < end {
            var itemEnd = itemStart
            while itemEnd < end, buffer[itemEnd] != Scorer.bar { itemEnd += 1 }
            if matchesAt(itemStart, itemEnd, token) {
                if itemStart + token.count == itemEnd { return exact }
                best = max(best, prefix)
            } else if best < wordPrefix {
                var i = itemStart
                while i < itemEnd {
                    if buffer[i] == Scorer.space, matchesAt(i + 1, itemEnd, token) { best = wordPrefix; break }
                    i += 1
                }
            }
            itemStart = itemEnd + 1
        }
        return best
    }

    private func listContains(_ field: Field, _ query: [UInt8]) -> Bool {
        let start = Int(field.start), end = start + Int(field.count)
        var itemStart = start
        while itemStart < end {
            var itemEnd = itemStart
            while itemEnd < end, buffer[itemEnd] != Scorer.bar { itemEnd += 1 }
            if itemEnd - itemStart == query.count, matchesAt(itemStart, itemEnd, query) { return true }
            itemStart = itemEnd + 1
        }
        return false
    }

    private func equals(_ field: Field, _ query: [UInt8]) -> Bool {
        Int(field.count) == query.count && matchesAt(Int(field.start), Int(field.start + field.count), query)
    }

    private func hasPrefix(_ field: Field, _ query: [UInt8]) -> Bool {
        matchesAt(Int(field.start), Int(field.start + field.count), query)
    }

    private func contains(_ field: Field, _ token: [UInt8]) -> Bool {
        let start = Int(field.start), end = Int(field.start + field.count)
        guard end - start >= token.count else { return false }
        for i in start ... (end - token.count) where matchesAt(i, end, token) { return true }
        return false
    }

    @inline(__always)
    private func matchesAt(_ position: Int, _ end: Int, _ token: [UInt8]) -> Bool {
        guard end - position >= token.count else { return false }
        for (offset, byte) in token.enumerated() where buffer[position + offset] != byte { return false }
        return true
    }
}
