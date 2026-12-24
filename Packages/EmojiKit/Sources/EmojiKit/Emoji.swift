import Foundation

/// A Unicode emoji version such as 15.1. Comparable, so `version <= .init(15, 1)` works.
public struct EmojiVersion: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int

    public init(_ major: Int, _ minor: Int = 0) {
        self.major = major
        self.minor = minor
    }

    /// Parses "15.1" or "15".
    public init?(_ text: String) {
        let parts = text.split(separator: ".")
        guard (1 ... 2).contains(parts.count), let major = Int(parts[0]) else { return nil }
        let minor = parts.count == 2 ? Int(parts[1]) : 0
        guard let minor, major >= 0, minor >= 0, major < 600, minor < 100 else { return nil }
        self.init(major, minor)
    }

    init(encoded: UInt16) { self.init(Int(encoded) / 100, Int(encoded) % 100) }
    var encoded: UInt16 { UInt16(major * 100 + minor) }

    public static func < (a: Self, b: Self) -> Bool { (a.major, a.minor) < (b.major, b.minor) }
    public var description: String { "\(major).\(minor)" }
}

/// Fitzpatrick skin tones, in keyboard order. `rawValue` is stable and safe to persist.
public enum SkinTone: Int, CaseIterable, Codable, Sendable {
    case none = 0, light, mediumLight, medium, mediumDark, dark

    /// The modifier code point (U+1F3FB…U+1F3FF), or nil for `.none`.
    public var modifier: Unicode.Scalar? {
        self == .none ? nil : Unicode.Scalar(0x1F3FA + UInt32(rawValue))
    }

    /// English name as CLDR uses it, e.g. "medium-light skin tone"; "default" for `.none`.
    public var name: String {
        switch self {
        case .none: return "default"
        case .light: return "light skin tone"
        case .mediumLight: return "medium-light skin tone"
        case .medium: return "medium skin tone"
        case .mediumDark: return "medium-dark skin tone"
        case .dark: return "dark skin tone"
        }
    }
}

/// One skin-tone form of an emoji.
public struct SkinToneVariant: Hashable, Sendable {
    /// One tone per person, left to right as written. A single tone means every person in the
    /// emoji has that tone (for one-person emoji it is simply the tone).
    public let tones: [SkinTone]
    public let string: String
    public let version: EmojiVersion
}

/// A top-level emoji group ("Smileys & Emotion", …, "Flags"), in keyboard order.
public struct EmojiGroup: Hashable, Sendable, Identifiable {
    /// Position in keyboard order, starting at 0.
    public let id: Int
    public let name: String
}

/// A base emoji (no skin tone applied). Cheap to copy: it refers into the loaded index.
public struct Emoji: Hashable, Sendable, Identifiable {
    let store: EmojiStore
    let maxVersion: UInt16
    /// Stable position in the bundled data, which is also standard keyboard order.
    public let id: Int

    var record: Record { store.records[id] }

    /// The emoji itself, fully qualified, without any skin tone.
    public var character: String { store.string(record.character) }
    /// CLDR short name, e.g. "thumbs up", "flag: India".
    public var name: String { store.string(record.name) }
    /// CLDR keywords plus EmojiKit's curated aliases, folded to lower case without accents.
    public var keywords: [String] { store.list(record.keywords) + store.list(record.aliases) }
    public var group: EmojiGroup {
        let id = Int(store.subgroupGroup[Int(record.subgroup)])
        return EmojiGroup(id: id, name: store.groupNames[id])
    }
    /// Unicode subgroup, e.g. "face-smiling", "hand-fingers-closed".
    public var subgroup: String { store.subgroupNames[Int(record.subgroup)] }
    /// The Unicode emoji version that introduced this emoji.
    public var version: EmojiVersion { EmojiVersion(encoded: record.version) }

    /// Skin-tone forms this Mac can draw, in Unicode order. Empty if the emoji has none.
    public var skinToneVariants: [SkinToneVariant] {
        store.variants(of: record).compactMap { v in
            v.version <= maxVersion ? SkinToneVariant(tones: v.tones, string: v.string, version: EmojiVersion(encoded: v.version)) : nil
        }
    }

    public var supportsSkinTones: Bool { !skinToneVariants.isEmpty }

    /// True when a separate tone can be set for each person (handshake, couples, people holding
    /// hands…). `string(skinTone:)` still gives every person the same tone.
    public var isMultiPerson: Bool { skinToneVariants.contains { $0.tones.count > 1 } }

    /// The emoji with one tone applied to everyone in it. Falls back to the plain emoji when
    /// the tone is `.none` or the emoji has no such variant.
    public func string(skinTone: SkinTone) -> String {
        guard skinTone != .none else { return character }
        return string(skinTones: [skinTone])
    }

    /// The emoji with a tone per person, e.g. `[.light, .dark]` for a two-person emoji. Equal
    /// tones collapse to one. Falls back to the plain emoji if that combination doesn't exist.
    public func string(skinTones: [SkinTone]) -> String {
        var tones = skinTones
        if Set(tones).count == 1 { tones = [tones[0]] }
        guard !tones.isEmpty, !tones.contains(.none) else { return character }
        for v in store.variants(of: record) where v.tones == tones && v.version <= maxVersion {
            return v.string
        }
        return character
    }

    public static func == (a: Emoji, b: Emoji) -> Bool { a.id == b.id && a.store === b.store }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

extension Emoji: CustomStringConvertible {
    public var description: String { "\(character) \(name)" }
}

/// A search or listing result: the emoji plus the string to show and insert, with the
/// preferred skin tone already applied.
public struct EmojiMatch: Hashable, Sendable {
    public let emoji: Emoji
    public let string: String
}

/// One group of emoji for the empty-query grid.
public struct EmojiSection: Sendable {
    public let group: EmojiGroup
    public let matches: [EmojiMatch]
}
