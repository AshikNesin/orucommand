@testable import EmojiKit
import Foundation
import Testing

@Suite("Recents")
struct RecentsTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EmojiKitRecents-\(UUID().uuidString)")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 24 * 3600

    @Test func emptyByDefault() {
        defer { cleanUp() }
        #expect(EmojiRecents(directory: directory).items().isEmpty)
    }

    @Test func mostRecentFirstForEqualUse() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory)
        recents.record("😀", at: now)
        recents.record("🎉", at: now + 60)
        recents.record("👍", at: now + 120)
        #expect(recents.items(at: now + 180) == ["👍", "🎉", "😀"])
    }

    @Test func frequentBeatsRecentOneOff() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory)
        for i in 0 ..< 4 { recents.record("😂", at: now + Double(i)) }
        recents.record("🎉", at: now + 3600)
        #expect(recents.items(at: now + 7200) == ["😂", "🎉"])
    }

    @Test func oldUseFadesBehindRecentUse() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory)   // half-life: a week
        for i in 0 ..< 4 { recents.record("😂", at: now + Double(i)) }
        recents.record("🎉", at: now + 30 * day)
        // 4 uses 30 days ago are worth 4 × 0.5^(30/7) ≈ 0.2, less than 1 use today.
        #expect(recents.items(at: now + 30 * day + 60) == ["🎉", "😂"])
    }

    @Test func persistsAcrossInstances() {
        defer { cleanUp() }
        let first = EmojiRecents(directory: directory)
        first.record("🚀", at: now)
        first.record("✅", at: now + 1)
        first.record("✅", at: now + 2)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(EmojiRecents.fileName).path))
        let second = EmojiRecents(directory: directory)
        #expect(second.items(at: now + 3) == ["✅", "🚀"])
    }

    @Test func skinTonesShareAnEntryAndKeepTheLastForm() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory)
        recents.record("👍🏻", at: now)
        recents.record("😀", at: now + 1)
        recents.record("👍🏿", at: now + 2)
        #expect(recents.items(at: now + 3) == ["👍🏿", "😀"])
    }

    @Test func removeClearAndLimit() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory)
        recents.record("😀", at: now)
        recents.record("🎉", at: now + 1)
        recents.record("👍", at: now + 2)
        #expect(recents.items(at: now + 3, limit: 2) == ["👍", "🎉"])
        recents.remove("🎉")
        #expect(recents.items(at: now + 3) == ["👍", "😀"])
        recents.clear()
        #expect(recents.items().isEmpty)
        #expect(EmojiRecents(directory: directory).items().isEmpty)
    }

    @Test func capacityKeepsTheBest() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory, capacity: 3)
        recents.record("😂", at: now)
        recents.record("😂", at: now + 1)
        for (i, e) in ["🎉", "👍", "🚀"].enumerated() { recents.record(e, at: now + 10 + Double(i)) }
        let items = recents.items(at: now + 20)
        #expect(items.count == 3)
        #expect(items.first == "😂")
        #expect(!items.contains("🎉"))   // the oldest one-off goes
    }

    @Test func corruptFileStartsEmpty() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent(EmojiRecents.fileName))
        let recents = EmojiRecents(directory: directory)
        #expect(recents.items().isEmpty)
        recents.record("😀", at: now)
        #expect(EmojiRecents(directory: directory).items(at: now) == ["😀"])
    }

    @Test func indexAppliesPreferredToneToRecents() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory)
        recents.record("👍🏻", at: now)
        recents.record("🫱🏻‍🫲🏿", at: now + 1)   // mixed tones: kept as chosen
        recents.record("😀", at: now + 2)
        recents.record("not an emoji", at: now + 3)
        let matches = Fixtures.all.recentEmoji(from: recents, skinTone: .medium)
        #expect(matches.map(\.string) == ["😀", "🫱🏻‍🫲🏿", "👍🏽"])
        #expect(matches.map(\.emoji.character) == ["😀", "🤝", "👍"])
        #expect(Fixtures.all.recentEmoji(from: recents, limit: 1).count == 1)
    }

    @Test func recordMatch() {
        defer { cleanUp() }
        let recents = EmojiRecents(directory: directory)
        let match = Fixtures.all.search("thumbs up", skinTone: .dark)[0]
        recents.record(match, at: now)
        #expect(recents.items(at: now) == ["👍🏿"])
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}
