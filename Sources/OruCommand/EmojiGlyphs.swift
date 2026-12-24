import AppKit
import CoreText
import ImageIO

/// Emoji pictures read straight from the system emoji font.
///
/// Drawing an emoji as text works, but Core Text then keeps the decoded picture of every emoji
/// it has drawn for the life of the process (about 50 KB each, with no way to empty it), so
/// browsing the grid would grow memory without limit. The font stores each emoji as a small PNG
/// at several sizes (its `sbix` table); reading the PNG ourselves keeps nothing behind but the
/// bitmaps `IconCache` chooses to hold. Anything unexpected returns nil and the caller draws
/// the emoji as text instead.
final class EmojiGlyphs: @unchecked Sendable {
    static let shared = EmojiGlyphs()

    private let font: CTFont
    /// The whole table, mapped from the font file rather than copied into memory.
    private let table: Data?
    private var strikes: [(ppem: Int, offset: Int)] = []
    private var glyphCount = 0

    private init() {
        font = CTFontCreateWithName("AppleColorEmoji" as CFString, 32, nil)
        glyphCount = CTFontGetGlyphCount(font)
        table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableSbix), []) as Data?
        guard let table, table.count > 8 else { return }
        let count = u32(4)
        guard count > 0, count < 64, table.count >= 8 + 4 * count else { return }
        for index in 0..<count {
            let offset = u32(8 + 4 * index)
            guard offset + 4 + 4 * (glyphCount + 1) <= table.count else { continue }
            strikes.append((u16(offset), offset))
        }
        strikes.sort { $0.ppem < $1.ppem }
    }

    private func u16(_ offset: Int) -> Int {
        guard let table else { return 0 }
        let base = table.startIndex + offset
        return Int(table[base]) << 8 | Int(table[base + 1])
    }

    private func u32(_ offset: Int) -> Int { u16(offset) << 16 | u16(offset + 2) }

    /// The picture for an emoji, from the smallest stored size that is at least `pixels` across.
    func image(for emoji: String, pixels: Int) -> CGImage? {
        guard let table, !strikes.isEmpty, let glyph = glyph(for: emoji) else { return nil }
        let strike = strikes.first { $0.ppem >= pixels } ?? strikes[strikes.count - 1]
        return image(glyph: glyph, strike: strike.offset, table: table, depth: 0)
    }

    private func image(glyph: Int, strike: Int, table: Data, depth: Int) -> CGImage? {
        guard glyph >= 0, glyph < glyphCount, depth < 4 else { return nil }
        let start = strike + u32(strike + 4 + 4 * glyph)
        let end = strike + u32(strike + 4 + 4 * (glyph + 1))
        // Each record: two origin offsets, a four-letter type, then the data.
        guard end > start + 8, end <= table.count else { return nil }
        let base = table.startIndex
        let type = String(decoding: table[(base + start + 4)..<(base + start + 8)], as: UTF8.self)
        switch type {
        case "dupe":
            // The same picture as another glyph.
            guard end >= start + 10 else { return nil }
            return image(glyph: u16(start + 8), strike: strike, table: table, depth: depth + 1)
        case "png ":
            let bytes = table.subdata(in: (base + start + 8)..<(base + end))
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        default:
            return nil
        }
    }

    /// An emoji, however many characters it is made of, is one glyph in the emoji font.
    private func glyph(for emoji: String) -> Int? {
        let string = NSAttributedString(string: emoji, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
        let line = CTLineCreateWithAttributedString(string)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], runs.count == 1, CTRunGetGlyphCount(runs[0]) == 1 else { return nil }
        // A character the emoji font lacks is drawn by another font: not ours to read.
        let attributes = CTRunGetAttributes(runs[0]) as NSDictionary
        guard let used = attributes[kCTFontAttributeName], CFEqual(CTFontCopyPostScriptName(used as! CTFont), CTFontCopyPostScriptName(font)) else { return nil }
        var glyph = CGGlyph(0)
        CTRunGetGlyphs(runs[0], CFRange(location: 0, length: 1), &glyph)
        return glyph == 0 ? nil : Int(glyph)
    }
}
