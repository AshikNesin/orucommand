import CoreText
@testable import EmojiKit
import Foundation
import Testing

@Suite("Skin tones")
struct SkinToneTests {
    let index = Fixtures.all

    @Test func singlePersonVariants() throws {
        let thumbs = try #require(index.emoji(for: "👍"))
        #expect(thumbs.supportsSkinTones)
        #expect(!thumbs.isMultiPerson)
        #expect(thumbs.skinToneVariants.map(\.string) == ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        #expect(thumbs.skinToneVariants.map(\.tones) == SkinTone.allCases.dropFirst().map { [$0] })
        #expect(thumbs.string(skinTone: .medium) == "👍🏽")
        #expect(thumbs.string(skinTone: .none) == "👍")
    }

    @Test func emojiWithoutTones() throws {
        let grin = try #require(index.emoji(for: "😀"))
        #expect(!grin.supportsSkinTones)
        #expect(grin.string(skinTone: .dark) == "😀")
        #expect(index.search("grinning face", skinTone: .dark).first?.string == "😀")
    }

    @Test func preferredToneAppliedToResults() {
        #expect(index.search("thumbs up", skinTone: .dark).first?.string == "👍🏿")
        #expect(index.search("wave", skinTone: .light).first?.string == "👋🏻")
        #expect(index.search("thumbs up", skinTone: .dark).first?.emoji.character == "👍")
    }

    @Test func hairStylesKeepTheirTones() throws {
        let redHair = try #require(index.emoji(for: "👨‍🦰"))
        #expect(redHair.name == "man: red hair")
        #expect(redHair.string(skinTone: .medium) == "👨🏽‍🦰")
        #expect(redHair.skinToneVariants.count == 5)
    }

    @Test func multiPersonUsesOneToneForEveryone() throws {
        let handshake = try #require(index.emoji(for: "🤝"))
        #expect(handshake.isMultiPerson)
        #expect(handshake.skinToneVariants.count == 25)
        #expect(handshake.string(skinTone: .light) == "🤝🏻")
        #expect(handshake.string(skinTones: [.light, .dark]) == "🫱🏻‍🫲🏿")
        #expect(handshake.string(skinTones: [.medium, .medium]) == "🤝🏽")

        let holding = try #require(index.emoji(for: "🧑‍🤝‍🧑"))
        #expect(holding.string(skinTone: .medium) == "🧑🏽‍🤝‍🧑🏽")
        #expect(holding.string(skinTones: [.light, .mediumDark]) == "🧑🏻‍🤝‍🧑🏾")

        let kiss = try #require(index.emoji(for: "💏"))
        #expect(kiss.string(skinTone: .dark) == "💏🏿")
        #expect(kiss.string(skinTones: [.dark, .light]) == "🧑🏿‍❤️‍💋‍🧑🏻")

        let bunnies = try #require(index.emoji(for: "👯‍♀️"))
        #expect(bunnies.string(skinTone: .mediumLight) == "👯🏼‍♀️")
    }

    @Test func unknownCombinationFallsBack() throws {
        let thumbs = try #require(index.emoji(for: "👍"))
        #expect(thumbs.string(skinTones: [.light, .dark]) == "👍")
        #expect(thumbs.string(skinTones: []) == "👍")
    }

    @Test func variantsResolveToTheirBase() {
        #expect(index.emoji(for: "🫱🏻‍🫲🏿")?.character == "🤝")
        #expect(index.emoji(for: "👨🏽‍🦰")?.character == "👨‍🦰")
        #expect(index.emoji(for: "🧑🏿‍❤️‍💋‍🧑🏻")?.character == "💏")
        #expect(index.emoji(for: "not an emoji") == nil)
    }

    @Test func toneMetadata() {
        #expect(SkinTone.medium.modifier == Unicode.Scalar(0x1F3FD))
        #expect(SkinTone.none.modifier == nil)
        #expect(SkinTone(rawValue: 5) == .dark)
        #expect(SkinTone.mediumLight.name == "medium-light skin tone")
    }
}

@Suite("Availability")
struct AvailabilityTests {
    @Test func versionCapHidesNewerEmoji() throws {
        let old = try EmojiIndex.bundled(availability: .upTo(EmojiVersion(13, 0)))
        #expect(old.count < Fixtures.all.count)
        #expect(old.allEmoji.allSatisfy { $0.version <= EmojiVersion(13, 0) })
        #expect(old.availableVersion == EmojiVersion(13, 0))
        #expect(old.search("melting face").isEmpty)                 // Emoji 14.0
        #expect(old.search("lighthouse").isEmpty)                   // Emoji 18.0
        #expect(old.emoji(for: "🫠") == nil)
        #expect(old.search("thumbs up").first?.string == "👍")      // Emoji 0.6
        #expect(old.sections().reduce(0) { $0 + $1.matches.count } == old.count)
    }

    @Test func versionCapHidesNewerSkinTones() throws {
        let old = try EmojiIndex.bundled(availability: .upTo(EmojiVersion(13, 1)))
        let handshake = try #require(old.emoji(for: "🤝"))   // E3.0, tones added in E14.0
        #expect(!handshake.supportsSkinTones)
        #expect(handshake.string(skinTone: .light) == "🤝")
        #expect(old.search("handshake", skinTone: .light).first?.string == "🤝")

        let holding = try #require(old.emoji(for: "🧑‍🤝‍🧑"))   // E12.0 tones; mixed added in E12.1
        #expect(holding.skinToneVariants.count == 25)
        let older = try EmojiIndex.bundled(availability: .upTo(EmojiVersion(12, 0)))
        #expect(try #require(older.emoji(for: "🧑‍🤝‍🧑")).skinToneVariants.count == 15)
    }

    @Test func systemProbeIsPlausible() throws {
        let system = try EmojiIndex.bundled(availability: .system)
        // macOS 13 already draws Emoji 15.0; nothing can be newer than the data.
        #expect(system.availableVersion >= EmojiVersion(15, 0))
        #expect(system.availableVersion <= EmojiVersion(18, 0))
        #expect(system.allEmoji.allSatisfy { $0.version <= system.availableVersion })
    }

    @Test func glyphCheck() {
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 20, nil)
        #expect(SystemEmojiSupport.canDraw("😀", font: font))
        #expect(SystemEmojiSupport.canDraw("❤️", font: font))
        #expect(SystemEmojiSupport.canDraw("🇮🇳", font: font))
        #expect(SystemEmojiSupport.canDraw("👨🏽‍🦰", font: font))
        #expect(!SystemEmojiSupport.canDraw("\u{E000}", font: font))        // private use
        #expect(!SystemEmojiSupport.canDraw("A", font: font))
        #expect(!SystemEmojiSupport.canDraw("😀\u{200D}🐈", font: font))   // not a real sequence
    }

    @Test func cachedProbeWritesFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EmojiKitTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = try EmojiIndex.bundled(availability: .systemCached(in: directory))
        let data = try Data(contentsOf: directory.appendingPathComponent("emoji-support.json"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json["maxVersion"] == index.availableVersion.description)
        #expect(json["dataVersion"] == "18.0")
        #expect(json["osBuild"] == ProcessInfo.processInfo.operatingSystemVersionString)
    }
}

@Suite("Normalisation")
struct NormalisationTests {
    @Test func rules() {
        #expect(SearchText.normalize("Flag: U.S. Virgin Islands") == "flag us virgin islands")
        #expect(SearchText.normalize("Piñata") == "pinata")
        #expect(SearchText.normalize("T-Rex") == "t rex")
        #expect(SearchText.normalize("-1") == "-1")
        #expect(SearchText.normalize("+1") == "+1")
        #expect(SearchText.normalize(":heart_eyes:") == "heart eyes")
        #expect(SearchText.normalize("keycap: #") == "keycap #")
        #expect(SearchText.normalize("  ") == "")
    }
}
