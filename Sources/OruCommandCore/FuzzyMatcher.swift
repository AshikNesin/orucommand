import Foundation

/// Text prepared once for matching: case and accents folded, with a flag on every character that
/// starts a word ("Visual Studio Code", "QuickTime", "1Password").
public struct SearchKey {
    public let text: String
    let units: [UInt16]
    let boundary: [Bool]

    public init(_ text: String) {
        self.text = text
        var units: [UInt16] = []
        var boundary: [Bool] = []
        units.reserveCapacity(text.utf16.count)
        boundary.reserveCapacity(text.utf16.count)

        enum Kind { case none, lower, upper, digit, other }
        var previous = Kind.none
        for character in text {
            let kind: Kind
            if character.isNumber { kind = .digit }
            else if character.isLetter { kind = character.isUppercase ? .upper : .lower }
            else { kind = .none }

            let startsWord: Bool
            switch (previous, kind) {
            case (_, .none): startsWord = false
            case (.none, _): startsWord = true
            case (.lower, .upper): startsWord = true
            case (.digit, .lower), (.digit, .upper), (.lower, .digit), (.upper, .digit): startsWord = true
            default: startsWord = false
            }
            previous = kind

            var first = true
            for unit in SearchKey.fold(character).utf16 {
                units.append(unit)
                boundary.append(first && startsWord)
                first = false
            }
        }
        self.units = units
        self.boundary = boundary
    }

    static func fold(_ character: Character) -> String {
        if character.isASCII { return character.lowercased() }
        return String(character).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                         locale: nil)
    }
}

/// A typed query, split into words. Every word has to match.
public struct FuzzyQuery {
    public let raw: String
    let tokens: [[UInt16]]

    public init(_ raw: String) {
        self.raw = raw
        tokens = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { word in
            var units: [UInt16] = []
            for character in word { units.append(contentsOf: SearchKey.fold(character).utf16) }
            return units
        }
    }

    public var isEmpty: Bool { tokens.isEmpty }
}

/// Scores how well a query matches a name, from 0 (no match) to 100 (the same text).
///
/// A match is built from runs of consecutive letters. Runs that start a word are what people
/// type ("vsc", "vis stu", "chr"), so they score high. A run that starts inside a word is
/// allowed when it is the whole query ("code" in "Xcode"); mixed with other runs it is allowed
/// only in longer queries, so that scattered letters don't match everything.
public struct FuzzyMatcher {
    private var score: [Double] = []
    private var previousScore: [Double] = []
    private var strongRun: [Bool] = []
    private var previousStrongRun: [Bool] = []
    private var loose: [Int] = []
    private var previousLoose: [Int] = []
    private var jumps: [Int] = []
    private var previousJumps: [Int] = []

    public init() {}

    private static let textStart = 16.0
    private static let wordStart = 9.0
    private static let strongConsecutive = 10.0
    private static let weakConsecutive = 6.0
    private static let looseStart = 2.0
    private static let gapCost = 0.4
    private static let leadCost = 0.3
    private static let coverageBonus = 10.0
    private static let exactBonus = 15.0

    public mutating func score(_ query: FuzzyQuery, in key: SearchKey) -> Double {
        if query.tokens.isEmpty || key.units.isEmpty { return 0 }
        var total = 0.0
        for token in query.tokens {
            let one = score(token: token, in: key)
            if one <= 0 { return 0 }
            total += one
        }
        return total / Double(query.tokens.count)
    }

    private mutating func score(token: [UInt16], in key: SearchKey) -> Double {
        let text = key.units
        let m = token.count, n = text.count
        if m == 0 || m > n { return 0 }

        // Cheap rejection before the real work: the letters must appear in order.
        var next = 0
        for unit in text where unit == token[next] {
            next += 1
            if next == m { break }
        }
        if next < m { return 0 }

        if score.count < n {
            score = Array(repeating: 0, count: n)
            previousScore = score
            strongRun = Array(repeating: false, count: n)
            previousStrongRun = strongRun
            loose = Array(repeating: 0, count: n)
            previousLoose = loose
            jumps = loose
            previousJumps = loose
        }
        let none = -Double.infinity

        for i in 0..<m {
            swap(&score, &previousScore)
            swap(&strongRun, &previousStrongRun)
            swap(&loose, &previousLoose)
            swap(&jumps, &previousJumps)

            // Best earlier match of token[i-1] that leaves a gap before position j, kept as
            // (score + gapCost * position) so the gap penalty stays linear in one pass.
            var bestGap = none
            var bestGapLoose = 0
            var bestGapJumps = 0

            for j in 0..<n {
                if i > 0, j >= 2, previousScore[j - 2] > none {
                    let candidate = previousScore[j - 2] + FuzzyMatcher.gapCost * Double(j - 2)
                    if candidate > bestGap {
                        bestGap = candidate
                        bestGapLoose = previousLoose[j - 2]
                        bestGapJumps = previousJumps[j - 2]
                    }
                }
                guard text[j] == token[i], j >= i else { score[j] = none; continue }

                let isStart = key.boundary[j]
                let startBonus = j == 0 ? FuzzyMatcher.textStart
                    : (isStart ? FuzzyMatcher.wordStart : FuzzyMatcher.looseStart)

                if i == 0 {
                    score[j] = startBonus - FuzzyMatcher.leadCost * Double(min(j, 15))
                    strongRun[j] = isStart || j == 0
                    loose[j] = (isStart || j == 0) ? 0 : 1
                    jumps[j] = 0
                    continue
                }

                var best = none
                var bestStrong = false
                var bestLoose = 0
                var bestJumps = 0
                if previousScore[j - 1] > none {
                    let strong = previousStrongRun[j - 1]
                    let run = strong ? FuzzyMatcher.strongConsecutive : FuzzyMatcher.weakConsecutive
                    best = previousScore[j - 1] + max(run, isStart ? FuzzyMatcher.wordStart : 0)
                    bestStrong = strong || isStart
                    bestLoose = previousLoose[j - 1]
                    bestJumps = previousJumps[j - 1]
                }
                if bestGap > none {
                    let jumped = bestGap - FuzzyMatcher.gapCost * Double(j - 1) + startBonus
                    if jumped > best {
                        best = jumped
                        bestStrong = isStart
                        bestLoose = bestGapLoose + (isStart ? 0 : 1)
                        bestJumps = bestGapJumps + 1
                    }
                }
                score[j] = best
                strongRun[j] = bestStrong
                loose[j] = bestLoose
                jumps[j] = bestJumps
            }
        }

        var best = none
        var bestLoose = 0
        var bestJumps = 0
        for j in (m - 1)..<n where score[j] > best {
            best = score[j]
            bestLoose = loose[j]
            bestJumps = jumps[j]
        }
        if best == none { return 0 }

        // Letters that start inside a word are noise unless the whole query is one unbroken piece
        // ("code" in "Xcode") or the query is long enough for one slip to be believable.
        if bestLoose > 0, bestJumps > 0, bestLoose > (m >= 8 ? 2 : (m >= 5 ? 1 : 0)) { return 0 }

        let coverage = Double(m) / Double(n)
        var raw = best + FuzzyMatcher.coverageBonus * coverage
        if m == n { raw += FuzzyMatcher.exactBonus }
        let top = FuzzyMatcher.textStart + FuzzyMatcher.strongConsecutive * Double(m - 1)
            + FuzzyMatcher.coverageBonus + FuzzyMatcher.exactBonus
        return max(1, min(100, raw / top * 100))
    }
}
