import CoreText
import Foundation

/// Which emoji an index offers.
public enum EmojiAvailability: Sendable {
    /// Only emoji the running system's emoji font can draw (the default). The check runs once per
    /// process and costs a few milliseconds, most of it loading the emoji font.
    case system
    /// Same as `.system`, but the answer is saved in `emoji-support.json` in this directory and
    /// reused until the OS build or the data version changes, so later launches skip the font.
    case systemCached(in: URL)
    /// Emoji up to and including this Unicode emoji version.
    case upTo(EmojiVersion)
    /// Everything in the data file.
    case all
}

/// Works out the newest emoji version the system font can draw.
///
/// Emoji support grows one Unicode version at a time with OS updates, so instead of testing all
/// ~3,900 sequences this probes up to three emoji introduced in each version, newest first, and
/// stops at the first version where most of them render. The answer is cached for the life of
/// the process.
enum SystemEmojiSupport {
    static let cacheFileName = "emoji-support.json"

    private static let lock = NSLock()
    private static var cache: [String: EmojiVersion] = [:]

    private struct CacheFile: Codable {
        var osBuild: String
        var dataVersion: String
        var maxVersion: String
    }

    static func maxVersion(for store: EmojiStore, cacheDirectory: URL? = nil) -> EmojiVersion {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[store.unicodeVersion] { return cached }

        let osBuild = ProcessInfo.processInfo.operatingSystemVersionString
        let fileURL = cacheDirectory?.appendingPathComponent(cacheFileName)
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let file = try? JSONDecoder().decode(CacheFile.self, from: data),
           file.osBuild == osBuild, file.dataVersion == store.unicodeVersion,
           let version = EmojiVersion(file.maxVersion) {
            cache[store.unicodeVersion] = version
            return version
        }

        let version = probe(store)
        cache[store.unicodeVersion] = version
        if let fileURL {
            let file = CacheFile(osBuild: osBuild, dataVersion: store.unicodeVersion, maxVersion: version.description)
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(file).write(to: fileURL, options: .atomic)
        }
        return version
    }

    private static func probe(_ store: EmojiStore) -> EmojiVersion {
        // Candidates per version: base emoji introduced in it, lone code points first because
        // they can be checked with a direct glyph lookup, then sequences.
        var singles: [UInt16: [Record]] = [:], sequences: [UInt16: [Record]] = [:]
        for record in store.records {
            // A lone code point is at most 4 UTF-8 bytes, plus 3 for an optional U+FE0F.
            if record.character.count <= 4 || (record.character.count <= 7 && store.endsWithVS16(record.character)) {
                singles[record.version, default: []].append(record)
            } else {
                sequences[record.version, default: []].append(record)
            }
        }
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 20, nil)
        let versions = Set(singles.keys).union(sequences.keys).sorted(by: >)
        for version in versions {
            let probes = (singles[version, default: []] + sequences[version, default: []]).prefix(3)
            let drawn = probes.filter { canDraw(store.string($0.character), font: font) }.count
            if drawn * 2 > probes.count { return EmojiVersion(encoded: version) }
        }
        return EmojiVersion(0, 6)
    }

    /// True when the emoji font draws the string as a single glyph.
    static func canDraw(_ string: String, font: CTFont) -> Bool {
        let scalars = string.unicodeScalars.filter { $0.value != 0xFE0F }
        if scalars.count == 1 {
            // Direct cmap lookup: cheap, and avoids CoreText's slow fallback-font search for a
            // code point the font doesn't have.
            let units = Array(String(String.UnicodeScalarView(scalars)).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            return CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) && glyphs[0] != 0
        }
        // A sequence must lay out as one glyph from the emoji font (ligature), not several.
        let attributed = NSAttributedString(string: string, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attributed)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], runs.count == 1 else { return false }
        let run = runs[0]
        guard CTRunGetGlyphCount(run) == 1 else { return false }
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let runFontValue = attributes[kCTFontAttributeName as String] else { return false }
        let runFont = runFontValue as! CTFont
        guard CTFontCopyPostScriptName(runFont) as String == CTFontCopyPostScriptName(font) as String else { return false }
        var glyph = CGGlyph()
        CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
        return glyph != 0
    }
}
