// Plain assertion tests (no XCTest needed, so they run with just the Command Line Tools).
// Run with `make test`.
import Foundation
import OruCommandCore

var failures = 0
var checks = 0
func check(_ ok: Bool, _ message: String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL (line \(line)): \(message)") }
}

// MARK: Fuzzy matching

var matcher = FuzzyMatcher()
func score(_ query: String, _ name: String) -> Double {
    matcher.score(FuzzyQuery(query), in: SearchKey(name))
}

check(score("vsc", "Visual Studio Code") > 0, "initials match: vsc → Visual Studio Code")
check(score("VSC", "Visual Studio Code") == score("vsc", "Visual Studio Code"), "case doesn't matter")
check(score("gc", "Google Chrome") > 0, "two-word initials")
check(score("qt", "QuickTime Player") > 0, "a capital inside a word starts a word: QuickTime")
check(score("1p", "1Password") > 0, "a letter after a digit starts a word: 1Password")
check(score("wifi", "Wi‑Fi") > 0, "punctuation between words is skipped: wifi → Wi‑Fi")
check(score("cafe", "Café") > 0, "accents are ignored")
check(score("code", "Xcode") > 0, "an unbroken piece inside a word matches")
check(score("vis stu", "Visual Studio Code") > 0, "several words, each a prefix")
check(score("studio visual", "Visual Studio Code") > 0, "words in any order")
check(score("visual xyz", "Visual Studio Code") == 0, "every word has to match")
check(score("safari", "Safari") == 100, "the same text scores 100")
check(score("zzz", "Safari") == 0, "no match scores 0")
check(score("", "Safari") == 0, "an empty query matches nothing")
check(score("safarii", "Safari") == 0, "a query longer than the name can't match")

// Scattered letters are not a match.
check(score("set", "Screen Time") == 0, "set must not match Screen Time (letters from the middle of words)")
check(score("set", "Script Editor") == 0, "set must not match Script Editor")
check(score("sfr", "Safari") == 0, "a short query made of scattered letters doesn't match")
check(score("visul", "Visual Studio Code") > 0, "a longer query may have one slip")

// Ordering between kinds of match.
check(score("saf", "Safari") > score("saf", "1Password for Safari"), "a match at the start beats one at a later word")
check(score("cal", "Calendar") > score("cal", "Cisco AnyConnect Launcher"), "a prefix beats initials")
check(score("code", "Code") > score("code", "Xcode"), "a whole-name match beats a piece inside a word")
check(score("term", "Terminal") > score("term", "System Information"), "a word start beats the middle of a word")
check(score("note", "Notes") > score("note", "Notes Helper Long Name"), "between equal matches the shorter name wins")
check(score("vsc", "Visual Studio Code") > score("vsc", "Visual Studio Code Insiders"), "fuller cover of the name wins")

// MARK: Ranking

let names = ["Safari", "1Password for Safari", "Visual Studio Code", "Xcode", "Notes", "System Settings",
             "Terminal", "Telegram", "Calendar", "Calculator", "Slack", "Spotify"]
let candidates = names.map { Candidate(id: "app:" + $0, title: $0, bias: 2) }
    + [Candidate(id: "command:settings", title: "OruCommand Settings", aliases: ["Preferences"], bias: 1)]
func top(_ query: String, _ history: UsageHistory = UsageHistory(), now: TimeInterval = 1_000_000, limit: Int = 10) -> [String] {
    Ranker.rank(query: query, candidates: candidates, history: history, now: now, limit: limit)
        .map { candidates[$0.index].keys[0].text }
}

check(top("saf").first == "Safari", "saf → Safari first")
check(top("saf") == ["Safari", "1Password for Safari"], "saf finds both Safari entries, and nothing else")
check(top("vsc") == ["Visual Studio Code"], "vsc → Visual Studio Code only")
check(top("set").first == "System Settings", "set → System Settings before OruCommand Settings")
check(top("pref") == ["OruCommand Settings"], "a command is found by its other name")
check(top("").isEmpty, "an empty query ranks nothing")
check(top("s", limit: 3).count == 3, "the limit is respected")
check(top("t").prefix(2) == ["Telegram", "Terminal"] || top("t").prefix(2) == ["Terminal", "Telegram"], "t → both T apps first")

// Learning: what you pick for a query comes first for that query.
let day: TimeInterval = 24 * 3600
var history = UsageHistory()
check(top("te", history).first == "Telegram" || top("te", history).first == "Terminal", "te → a T app")
history.record(query: "te", item: "app:Terminal", now: 0)
check(top("te", history, now: 60).first == "Terminal", "after picking Terminal for te, it is first")
history.record(query: "te", item: "app:Telegram", now: 100)
history.record(query: "te", item: "app:Telegram", now: 200)
check(top("te", history, now: 300).first == "Telegram", "picked twice beats picked once")

// Recency: an old habit fades behind a new one.
var habit = UsageHistory()
for i in 0..<3 { habit.record(query: "s", item: "app:Slack", now: Double(i)) }
habit.record(query: "s", item: "app:Spotify", now: 120 * day)
check(top("s", habit, now: 120 * day + 1).first == "Spotify", "three picks four months ago lose to one pick today")
check(top("s", habit, now: 10).first == "Slack", "at the time, the habit won")

// A pick for one query helps related queries, but less.
var related = UsageHistory()
related.record(query: "cal", item: "app:Calculator", now: 0)
check(top("cal", related, now: 1).first == "Calculator", "exact query: Calculator first")
check(top("ca", related, now: 1).first == "Calculator", "shorter query benefits too")
check(top("calen", related, now: 1).first == "Calendar", "a query Calculator doesn't match is unaffected")
check(top("saf", related, now: 1).first == "Safari", "unrelated queries are unaffected")

// A learned pick outranks a better text match.
var stubborn = UsageHistory()
stubborn.record(query: "s", item: "app:1Password for Safari", now: 0)
check(top("s", stubborn, now: 1).first == "1Password for Safari", "one pick puts a weaker match first for that query")

// Overall use, for the empty state.
var overall = UsageHistory()
overall.record(query: "saf", item: "app:Safari", now: 0)
overall.record(query: "", item: "app:Notes", now: 10)
overall.record(query: "no", item: "app:Notes", now: 20)
check(overall.mostUsed(now: 30) == ["app:Notes", "app:Safari"], "most used: by count")
overall.record(query: "x", item: "app:Xcode", now: 200 * day)
check(overall.mostUsed(now: 200 * day).first == "app:Xcode", "most used: recent use beats old use")
check(overall.overall(item: "app:Safari", now: UsageHistory.halfLife) > 0.49
        && overall.overall(item: "app:Safari", now: UsageHistory.halfLife) < 0.51, "use halves every half-life")

// Forgetting.
var old = UsageHistory()
old.record(query: "saf", item: "app:Safari", now: 0)
let removed = old.prune(now: 365 * day)
check(removed.count == 2 && old.entries.isEmpty, "a single pick is forgotten within a year")
check(UsageHistory.normalize("  SAF  ") == "saf", "queries are stored trimmed and lower-cased")
check(UsageHistory.normalize(String(repeating: "a", count: 100)).count == UsageHistory.maxQueryLength, "long queries are cut")

// MARK: Storage

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("orucommand-tests-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: directory) }
if let store = UsageStore(directory: directory) {
    var saved = UsageHistory()
    store.save(saved.record(query: "saf", item: "app:Safari", now: 5))
    store.save(saved.record(query: "saf", item: "app:Safari", now: 6))
    store.save(saved.record(query: "te", item: "app:Terminal", now: 7))
    store.flush()
    let loaded = UsageStore(directory: directory)?.load()
    check(loaded?.entries == saved.entries, "history survives a restart")
    store.remove([(query: "te", item: "app:Terminal")])
    store.removeAll(item: "app:Safari")
    store.flush()
    check(UsageStore(directory: directory)?.load().entries == ["": ["app:Terminal": saved.entries[""]!["app:Terminal"]!]],
          "removed rows stay removed")
    let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("usage.sqlite").path)
    check((attributes?[.posixPermissions] as? NSNumber)?.intValue == 0o600, "the database is readable only by the user")
    let folder = try? FileManager.default.attributesOfItem(atPath: directory.path)
    check((folder?[.posixPermissions] as? NSNumber)?.intValue == 0o700, "its folder too")
} else {
    check(false, "couldn't open a store in a temporary folder")
}

// MARK: Shortcuts

final class MemoryStorage: ShortcutStorage {
    var saved: [String: String] = [:]
    func loadShortcuts() -> [String: String] { saved }
    func saveShortcuts(_ overrides: [String: String]) { saved = overrides }
}

let definitions = [
    ShortcutDefinition(id: "toggle", title: "Show", group: "General", scope: .global, defaultCombo: KeyCombo(Key.space, .option)),
    ShortcutDefinition(id: "second", title: "Second action", group: "Panel", scope: .panel, defaultCombo: KeyCombo(Key.returnKey, .command)),
    ShortcutDefinition(id: "pick", title: "Pick a row", group: "Panel", scope: .panel, kind: .rowPicker, defaultCombo: KeyCombo(Key.digits[0], .command)),
    ShortcutDefinition(id: "pin", title: "Pin", group: "Clipboard", scope: .panel, defaultCombo: KeyCombo(Key.p, .command)),
    ShortcutDefinition(id: "run", title: "Run", group: "Always", scope: .panel, defaultCombo: KeyCombo(Key.returnKey), isFixed: true),
    ShortcutDefinition(id: "unset", title: "No default", group: "Windows", scope: .global, defaultCombo: nil),
]
let storage = MemoryStorage()
let registry = ShortcutRegistry(storage: storage)
registry.register(definitions)
var notifications = 0
registry.observe { notifications += 1 }

check(KeyCombo(Key.space, .option).display == "⌥Space", "⌥Space is written the macOS way")
check(KeyCombo(Key.returnKey, [.command, .shift]).display == "⇧⌘↩", "modifiers in the order ⌃⌥⇧⌘")
check(KeyCombo(Key.left, .hyper).display == "⌃⌥⇧⌘←", "Hyper is all four")
check(KeyCombo(Key.p, .command).keycaps == ["⌘", "P"], "one keycap per key")
check(KeyCombo(stored: KeyCombo(Key.p, [.command, .option]).stored) == KeyCombo(Key.p, [.command, .option]), "a combination survives saving")
check(KeyCombo(stored: "nonsense") == nil, "bad saved text is rejected")

check(registry.combo(for: "toggle") == KeyCombo(Key.space, .option), "defaults apply")
check(registry.combo(for: "unset") == nil, "a shortcut can have no default")
check(registry.clashes().isEmpty, "the defaults don't clash")
check(!registry.hasChanges, "nothing changed yet")

registry.set(KeyCombo(Key.space, .command), for: "toggle")
check(registry.combo(for: "toggle") == KeyCombo(Key.space, .command), "a change applies")
check(registry.isChanged("toggle") && registry.hasChanges, "and is reported as changed")
check(storage.saved["toggle"] == KeyCombo(Key.space, .command).stored, "and is saved")
check(notifications == 1, "observers hear about it")
check(ShortcutRegistry(storage: storage).loadedCombo(definitions, "toggle") == KeyCombo(Key.space, .command), "and is there after a restart")
check(ShortcutRegistry.systemUse(of: KeyCombo(Key.space, .command)) == "Spotlight", "⌘Space is known to be Spotlight's")
check(ShortcutRegistry.systemUse(of: KeyCombo(Key.space, .option)) == nil, "⌥Space is free")

// Clashes, including between a global and a panel shortcut and through the row picker.
registry.set(KeyCombo(Key.returnKey, .command), for: "toggle")
check(Set(registry.clashes()["toggle"] ?? []) == ["second"], "global ⌘↩ clashes with the panel's ⌘↩")
check(Set(registry.clashes()["second"] ?? []) == ["toggle"], "and the clash is reported on both")
registry.set(KeyCombo(Key.digits[2], .command), for: "pin")
check(registry.clashes()["pin"] == ["pick"], "⌘3 clashes with the row picker's ⌘1–⌘9")
registry.set(KeyCombo(Key.digits[2], [.command, .shift]), for: "pin")
check(registry.clashes()["pin"] == nil, "⇧⌘3 doesn't")
registry.set(KeyCombo(Key.returnKey), for: "second")
check(registry.clashes()["second"] == ["run"], "a fixed shortcut takes part in clash checks")
registry.set(KeyCombo(Key.p, .command), for: "run")
check(registry.combo(for: "run") == KeyCombo(Key.returnKey), "a fixed shortcut can't be changed")

// Turning one off, and resetting.
registry.set(nil, for: "pin")
check(registry.combo(for: "pin") == nil && registry.isChanged("pin"), "a shortcut can be turned off")
check(storage.saved["pin"] == "", "off is saved as off, not as the default")
registry.reset("pin")
check(registry.combo(for: "pin") == KeyCombo(Key.p, .command), "one shortcut can be reset")
registry.resetAll()
check(!registry.hasChanges && storage.saved.isEmpty && registry.clashes().isEmpty, "Reset to defaults clears every change")
registry.set(KeyCombo(Key.space, .option), for: "toggle")
check(storage.saved["toggle"] == nil, "setting the default back stores nothing")

// What can be recorded.
check(registry.problem(with: KeyCombo(Key.p), for: "toggle") == .needsCommandOptionOrControl, "a global shortcut needs a modifier")
check(registry.problem(with: KeyCombo(Key.p, .shift), for: "toggle") == .needsCommandOptionOrControl, "shift alone isn't enough")
check(registry.problem(with: KeyCombo(122), for: "toggle") == nil, "a function key alone is fine globally")
check(registry.problem(with: KeyCombo(Key.p), for: "pin") == .needsModifier, "a letter alone would block typing in the panel")
check(registry.problem(with: KeyCombo(Key.tab), for: "pin") == nil, "a key that types nothing is fine in the panel")
check(registry.problem(with: KeyCombo(Key.digits[0]), for: "pick") == .needsModifier, "the row picker needs a modifier")
check(registry.problem(with: KeyCombo(Key.p, .control), for: "pin") == nil, "⌃P is fine")

// Finding the panel shortcut for a key press.
check(registry.panelShortcut(for: KeyCombo(Key.returnKey, .command))?.id == "second", "⌘↩ → second action")
check(registry.panelShortcut(for: KeyCombo(Key.digits[4], .command))?.row == 4, "⌘5 → row 5")
check(registry.panelShortcut(for: KeyCombo(Key.space, .option)) == nil, "a global shortcut isn't a panel shortcut")
registry.set(KeyCombo(Key.digits[0], .control), for: "pick")
check(registry.panelShortcut(for: KeyCombo(Key.digits[8], .control))?.row == 8, "a changed row picker moves all nine rows")
check(registry.panelShortcut(for: KeyCombo(Key.digits[4], .command)) == nil, "and frees the old ones")
check(registry.globalShortcuts.map(\.id) == ["toggle"], "only set global shortcuts are registered")

print(failures == 0 ? "All \(checks) checks passed." : "\(failures) of \(checks) checks failed.")
exit(failures == 0 ? 0 : 1)

extension ShortcutRegistry {
    /// A fresh registry over the same storage, as after a restart.
    func loadedCombo(_ definitions: [ShortcutDefinition], _ id: String) -> KeyCombo? {
        register(definitions)
        return combo(for: id)
    }
}
