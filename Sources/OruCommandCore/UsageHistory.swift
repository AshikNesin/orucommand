import Foundation

/// What the user picked, and for which typed query. This is what makes ranking learn.
///
/// Each (query, item) pair has one number that goes up by 1 on every pick and halves every
/// `halfLife`. So it is high for things picked often and recently, and fades for things no
/// longer used. The empty query "" holds each item's overall use, which fills the empty state.
public struct UsageHistory {
    public struct Entry: Equatable {
        public var score: Double
        public var last: TimeInterval
        public init(score: Double, last: TimeInterval) { self.score = score; self.last = last }
    }

    public static let halfLife: TimeInterval = 21 * 24 * 3600
    public static let maxQueryLength = 32
    /// Below this an entry is forgotten: one pick is gone after about five months.
    public static let forgetBelow = 0.01

    public private(set) var entries: [String: [String: Entry]] = [:]

    public init() {}

    public static func normalize(_ query: String) -> String {
        let folded = query.trimmingCharacters(in: .whitespaces)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return String(folded.prefix(maxQueryLength))
    }

    static func decayed(_ entry: Entry, now: TimeInterval) -> Double {
        let age = max(0, now - entry.last)
        return entry.score * pow(0.5, age / halfLife)
    }

    public mutating func load(query: String, item: String, entry: Entry) {
        entries[query, default: [:]][item] = entry
    }

    /// Records a pick and returns the rows that changed, for saving.
    @discardableResult
    public mutating func record(query: String, item: String, now: TimeInterval) -> [(query: String, item: String, entry: Entry)] {
        var changed: [(String, String, Entry)] = []
        var keys = [""]
        let normalized = UsageHistory.normalize(query)
        if !normalized.isEmpty { keys.append(normalized) }
        for key in keys {
            let old = entries[key]?[item]
            let entry = Entry(score: (old.map { UsageHistory.decayed($0, now: now) } ?? 0) + 1, last: now)
            entries[key, default: [:]][item] = entry
            changed.append((key, item, entry))
        }
        return changed
    }

    public mutating func forget(item: String) {
        for key in entries.keys { entries[key]?[item] = nil }
    }

    /// Overall use of an item, faded by time.
    public func overall(item: String, now: TimeInterval) -> Double {
        guard let entry = entries[""]?[item] else { return 0 }
        return UsageHistory.decayed(entry, now: now)
    }

    /// Items by overall use, most used first.
    public func mostUsed(now: TimeInterval) -> [String] {
        guard let all = entries[""] else { return [] }
        var scored: [(item: String, use: Double)] = []
        for (item, entry) in all {
            let use = UsageHistory.decayed(entry, now: now)
            if use >= UsageHistory.forgetBelow { scored.append((item, use)) }
        }
        scored.sort { a, b in a.use != b.use ? a.use > b.use : a.item < b.item }
        return scored.map(\.item)
    }

    /// Ranking boosts for one query, by item. Work this out once per keystroke.
    ///
    /// - An item picked before for exactly this query goes above everything that wasn't (200+).
    /// - An item picked for a related query ("vs" typed, "vsc" picked before, or the reverse) gets
    ///   up to 40, scaled by how much of the longer query the shorter one covers.
    /// - Overall use adds up to 10, which settles ties between equally good matches.
    public func boosts(for query: String, now: TimeInterval) -> [String: Double] {
        var boosts: [String: Double] = [:]
        for (item, entry) in entries[""] ?? [:] {
            let use = UsageHistory.decayed(entry, now: now)
            if use >= UsageHistory.forgetBelow { boosts[item] = 10 * (1 - exp(-use / 3)) }
        }
        let normalized = UsageHistory.normalize(query)
        guard !normalized.isEmpty else { return boosts }

        for (past, items) in entries where !past.isEmpty {
            let exact = past == normalized
            guard exact || past.hasPrefix(normalized) || normalized.hasPrefix(past) else { continue }
            let overlap = Double(min(past.count, normalized.count)) / Double(max(past.count, normalized.count))
            for (item, entry) in items {
                let use = UsageHistory.decayed(entry, now: now)
                guard use >= UsageHistory.forgetBelow else { continue }
                let boost = exact ? 200 + 20 * min(use, 10) : 40 * min(use, 3) / 3 * overlap
                boosts[item, default: 0] += boost
            }
        }
        return boosts
    }

    /// Drops entries that have faded away. Returns the (query, item) pairs removed.
    public mutating func prune(now: TimeInterval) -> [(query: String, item: String)] {
        var removed: [(String, String)] = []
        for (query, items) in entries {
            for (item, entry) in items where UsageHistory.decayed(entry, now: now) < UsageHistory.forgetBelow {
                entries[query]?[item] = nil
                removed.append((query, item))
            }
            if entries[query]?.isEmpty == true { entries[query] = nil }
        }
        return removed
    }
}

/// Something that can be searched for: its id, the names it answers to, and a small fixed bias
/// (apps slightly ahead of settings panes and commands when the match is equally good).
public struct Candidate {
    public let id: String
    public let keys: [SearchKey]
    public let bias: Double

    public init(id: String, title: String, aliases: [String] = [], bias: Double = 0) {
        self.id = id
        self.keys = ([title] + aliases).map(SearchKey.init)
        self.bias = bias
    }
}

public struct Ranked: Equatable {
    public let index: Int
    public let score: Double
}

public enum Ranker {
    /// Alternative names count a little less than the main name.
    static let aliasFactor = 0.9

    /// Matches every candidate against the query and returns the best ones, best first.
    public static func rank(query: String, candidates: [Candidate], history: UsageHistory,
                            now: TimeInterval, limit: Int) -> [Ranked] {
        let parsed = FuzzyQuery(query)
        guard !parsed.isEmpty else { return [] }
        let boosts = history.boosts(for: query, now: now)
        var matcher = FuzzyMatcher()
        var ranked: [Ranked] = []
        for (index, candidate) in candidates.enumerated() {
            var best = 0.0
            for (position, key) in candidate.keys.enumerated() {
                let score = matcher.score(parsed, in: key) * (position == 0 ? 1 : aliasFactor)
                if score > best { best = score }
            }
            guard best > 0 else { continue }
            ranked.append(Ranked(index: index, score: best + candidate.bias + (boosts[candidate.id] ?? 0)))
        }
        ranked.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            let a = candidates[$0.index].keys[0].text, b = candidates[$1.index].keys[0].text
            if a.count != b.count { return a.count < b.count }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
        if ranked.count > limit { ranked.removeSubrange(limit...) }
        return ranked
    }
}
