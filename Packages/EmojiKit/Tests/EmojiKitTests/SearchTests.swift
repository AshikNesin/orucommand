@testable import EmojiKit
import Foundation
import Testing

/// Shared indexes, loaded once. `.all` makes results independent of the Mac running the tests.
enum Fixtures {
    static let all = try! EmojiIndex.bundled(availability: .all)
}

private func top(_ query: String, _ count: Int = 1, index: EmojiIndex = Fixtures.all) -> [String] {
    index.search(query, limit: count).map(\.string)
}

@Suite("Data")
struct DataTests {
    @Test func loadsBundledData() throws {
        let index = Fixtures.all
        #expect(index.unicodeVersion == "18.0")
        #expect(index.cldrVersion == "49.1")
        #expect(index.count == 1923)
        #expect(index.groups.map(\.name) == ["Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink",
                                             "Travel & Places", "Activities", "Objects", "Symbols", "Flags"])
        #expect(index.availableVersion == EmojiVersion(18, 0))
    }

    @Test func everyEmojiHasANameAndGroup() {
        for emoji in Fixtures.all.allEmoji {
            #expect(!emoji.name.isEmpty, "\(emoji.character)")
            #expect(!emoji.subgroup.isEmpty)
            #expect(emoji.character.unicodeScalars.allSatisfy { !(0x1F3FB ... 0x1F3FF).contains($0.value) },
                    "base emoji must not carry a skin tone: \(emoji)")
        }
    }

    @Test func emojiMetadata() throws {
        let thumbs = try #require(Fixtures.all.emoji(for: "👍"))
        #expect(thumbs.name == "thumbs up")
        #expect(thumbs.group.name == "People & Body")
        #expect(thumbs.subgroup == "hand-fingers-closed")
        #expect(thumbs.version == EmojiVersion(0, 6))
        #expect(thumbs.keywords.contains("+1"))
        #expect(Fixtures.all.emoji(for: "🛙")?.name == "lighthouse")   // Emoji 18.0
    }

    @Test func rejectsMalformedData() {
        #expect(throws: EmojiDataError.self) { try EmojiIndex(data: Data("E\tnope\n".utf8), availability: .all) }
        #expect(throws: EmojiDataError.self) { try EmojiIndex(data: Data(), availability: .all) }
        #expect(throws: EmojiDataError.self) {
            try EmojiIndex(contentsOf: URL(fileURLWithPath: "/nonexistent/emoji.tsv"), availability: .all)
        }
    }

    @Test func versionParsing() {
        #expect(EmojiVersion("15.1") == EmojiVersion(15, 1))
        #expect(EmojiVersion("0.6")! < EmojiVersion("1.0")!)
        #expect(EmojiVersion("13.1")! > EmojiVersion("13.0")!)
        #expect(EmojiVersion("x") == nil)
        #expect(EmojiVersion(15, 1).description == "15.1")
    }
}

@Suite("Ranking")
struct RankingTests {
    @Test func exactNameFirst() {
        #expect(top("thumbs up") == ["👍"])
        #expect(top("cat") == ["🐈"])
        #expect(top("red heart") == ["❤️"])
        #expect(top("pickle") == ["🫝"])
    }

    @Test func namePrefixBeforeOtherMatches() {
        #expect(top("thumbs", 2) == ["👍", "👎"])
        #expect(top("thumbs u") == ["👍"])
        // Everything whose name starts with the query comes before anything that doesn't.
        for query in ["face", "smiling", "flag", "cat", "party"] {  // not "heart": its alias puts ❤️ first on purpose
            let names = Fixtures.all.search(query).map { SearchText.normalize($0.emoji.name) }
            let firstOther = names.firstIndex { !$0.hasPrefix(query) } ?? names.count
            let late = names[firstOther...].filter { $0.hasPrefix(query) }
            #expect(late.isEmpty, "\(query): \(late) after \(names[..<firstOther].count) prefix hits, first other: \(names[firstOther...].prefix(3))")
            #expect(firstOther > 0, "\(query)")
        }
    }

    @Test func nameWordsBeforeKeywords() {
        // "joy" is a word in both "face with tears of joy" and "cat with tears of joy"; the
        // emoji that only have it as a keyword must come later.
        let results = Fixtures.all.search("joy")
        let nameHits = results.prefix { SearchText.normalize($0.emoji.name).split(separator: " ").contains { $0.hasPrefix("joy") } }
        #expect(nameHits.count >= 2)
        #expect(results.count > nameHits.count)
    }

    @Test func shorterNameWinsTies() {
        let results = Fixtures.all.search("party", limit: 2).map(\.string)
        #expect(results == ["🎉", "🥳"])   // both alias hits; "party popper" is shorter
    }

    @Test func keywordMatches() {
        #expect(top("haha", 5).contains("😂"))
        #expect(top("celebration", 10).contains("🎉"))
        #expect(top("deal", 5).contains("🤝"))
    }

    @Test func substringFallback() {
        #expect(top("fish", 20).contains("🐡"))   // "blowfish"
    }

    @Test func noMatch() {
        #expect(Fixtures.all.search("qwxzzy").isEmpty)
        #expect(Fixtures.all.search("&&&").isEmpty)
    }

    @Test func limit() {
        #expect(Fixtures.all.search("face", limit: 3).count == 3)
        #expect(Fixtures.all.search("face", limit: 0).isEmpty)
    }

    @Test func everyNameFindsItsEmoji() {
        // Every 5th emoji keeps this quick in debug builds; EMOJIKIT_FULL_TESTS=1 checks them all.
        let index = Fixtures.all
        let step = ProcessInfo.processInfo.environment["EMOJIKIT_FULL_TESTS"] == nil ? 5 : 1
        for emoji in stride(from: 0, to: index.count, by: step).map({ index.allEmoji[$0] }) {
            let results = index.search(emoji.name, limit: 10).map(\.emoji)
            let wanted = SearchText.normalize(emoji.name)
            // Several emoji can share a name after folding; ours must be among those that do.
            let sameName = results.prefix { SearchText.normalize($0.name) == wanted }
            #expect(sameName.contains(emoji), "\(emoji) not found by its own name")
        }
    }
}

@Suite("Multi-word queries")
struct MultiWordTests {
    @Test func flags() {
        #expect(top("flag india") == ["🇮🇳"])
        #expect(top("india flag") == ["🇮🇳"])
        #expect(top("Flag: India") == ["🇮🇳"])
        #expect(top("flag united states") == ["🇺🇸"])
        #expect(top("flag japan") == ["🇯🇵"])
    }

    @Test func wordsInAnyOrderAndPartial() {
        #expect(top("tears joy", 2).contains("😂"))
        #expect(top("face tears", 3).contains("😂"))
        #expect(top("heart arrow") == ["💘"])
        #expect(top("sm cat", 5).contains("😺"))   // "grinning cat" has keyword "smile"
    }

    @Test func everyWordMustMatch() {
        #expect(Fixtures.all.search("flag qwxzzy").isEmpty)
    }

    @Test func caseDiacriticsAndPunctuation() {
        #expect(top("PIÑATA") == ["🪅"])
        #expect(top("pinata") == ["🪅"])
        #expect(top("Côte d’Ivoire") == ["🇨🇮"])
        #expect(top("cote d'ivoire") == ["🇨🇮"])
        #expect(top("  thumbs   up  ") == ["👍"])
    }
}

@Suite("Aliases")
struct AliasTests {
    @Test func commonAliases() {
        #expect(top("lol") == ["😂"])
        #expect(top("+1") == ["👍"])
        #expect(top("-1") == ["👎"])
        #expect(top("ok") == ["👌"])
        #expect(top("heart") == ["❤️"])
        #expect(top("tada") == ["🎉"])
        #expect(top("shrug") == ["🤷"])
        #expect(top("100") == ["💯"])
    }

    @Test func shortcodes() {
        #expect(top(":tada:") == ["🎉"])
        #expect(top(":+1:") == ["👍"])
        #expect(top("heart_eyes") == ["😍"])
        #expect(top(":thumbsup:") == ["👍"])
    }

    @Test func aliasesAreKeywords() throws {
        let laughing = try #require(Fixtures.all.emoji(for: "😂"))
        #expect(laughing.keywords.contains("lol"))
    }
}

@Suite("Listing")
struct ListingTests {
    @Test func emptyQueryReturnsKeyboardOrder() {
        let index = Fixtures.all
        let results = index.search("")
        #expect(results.count == index.count)
        #expect(results.map(\.emoji) == index.allEmoji)
        #expect(results.first?.string == "😀")
        #expect(index.search("   ", limit: 5).count == 5)
        #expect(zip(results, results.dropFirst()).allSatisfy { $0.emoji.id < $1.emoji.id })
    }

    @Test func sectionsFollowGroups() {
        let index = Fixtures.all
        let sections = index.sections()
        #expect(sections.map(\.group) == index.groups)
        #expect(sections.reduce(0) { $0 + $1.matches.count } == index.count)
        for section in sections {
            #expect(section.matches.allSatisfy { $0.emoji.group == section.group })
        }
        #expect(sections.last?.matches.contains { $0.string == "🇮🇳" } == true)
    }

    @Test func sectionsApplySkinTone() {
        let people = Fixtures.all.sections(skinTone: .mediumDark)[1]
        #expect(people.matches.first?.string == "👋🏾")
    }

    @Test func pastedEmojiFindsItself() {
        #expect(Fixtures.all.search("👍").first?.string == "👍")
        #expect(Fixtures.all.search("👍", skinTone: .dark).first?.string == "👍🏿")
        let toned = Fixtures.all.search("👍🏽")
        #expect(toned.count == 1)
        #expect(toned.first?.string == "👍🏽")
        #expect(toned.first?.emoji.character == "👍")
        #expect(Fixtures.all.search("❤").first?.emoji.character == "❤️")   // without U+FE0F
    }
}
