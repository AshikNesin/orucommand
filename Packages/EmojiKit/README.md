# EmojiKit

The emoji-search engine for OruCommand (PRD §6.3). A standalone Swift package: UI-free, no
network at run time, no dependencies, macOS 13+, Apple Silicon and Intel.

It loads a bundled Unicode emoji data set in a few milliseconds, searches it in well under a
millisecond, applies a preferred skin tone, hides emoji the running macOS can't draw, and keeps a
"recently used" list. Putting the emoji on the pasteboard and pasting is the app's job: EmojiKit
just returns the string.

| Data | Version |
| --- | --- |
| Unicode emoji (`emoji-test.txt`: list, order, groups, versions, skin tones) | **18.0** |
| Unicode CLDR annotations (`en`, `annotationsDerived/en`: names, keywords) | **49.1** |
| Emoji in the file | 1,923 base emoji, 2,040 skin-tone variants, 9 groups, 98 subgroups |
| Size on disk | `emoji.tsv` 208,477 bytes |

## Quick start

```swift
import EmojiKit

// Once, e.g. at launch on a background queue. Keep the index; it's immutable and thread-safe.
let support = appSupportURL                       // a directory your app owns
let index = try EmojiIndex.bundled(availability: .systemCached(in: support))
let recents = EmojiRecents(directory: support)

// Every keystroke.
let results = index.search("thumbs up", skinTone: settings.skinTone, limit: 60)
results.first?.string        // "👍🏽" — what to show and paste
results.first?.emoji.name    // "thumbs up"

// Empty query: the grid, in keyboard order, by group.
for section in index.sections(skinTone: settings.skinTone) {
    section.group.name       // "Smileys & Emotion"
    section.matches          // [EmojiMatch]
}

// Recents row.
let recent = index.recentEmoji(from: recents, skinTone: settings.skinTone, limit: 16)

// When the user picks one.
recents.record(match)        // then put match.string on the pasteboard
```

## Public API

### `EmojiIndex` (final class, `Sendable`)

| Member | What it does |
| --- | --- |
| `static func bundled(availability: EmojiAvailability = .system) throws -> EmojiIndex` | Loads the bundled data. |
| `init(contentsOf: URL, availability:)`, `init(data: Data, availability:)` | Loads a data file from elsewhere (e.g. if your build copies `emoji.tsv` itself). |
| `static var bundledDataURL: URL?` | Where the bundled `emoji.tsv` was found, or nil. |
| `search(_ query: String, skinTone: SkinTone = .none, limit: Int = .max) -> [EmojiMatch]` | Ranked search (below). A blank query returns everything in keyboard order. A pasted emoji, with or without a tone, finds itself. |
| `sections(skinTone:) -> [EmojiSection]` | Everything, in keyboard order, grouped for a sectioned grid. Empty groups are left out. |
| `allEmoji: [Emoji]` | Everything offered, in keyboard order. |
| `emoji(for: String) -> Emoji?` | Looks up a base emoji, any skin-tone form, or a form without U+FE0F. |
| `recentEmoji(from: EmojiRecents, skinTone:, limit: Int = 24) -> [EmojiMatch]` | Recents as matches. Applies the preferred tone, except to mixed-tone strings (e.g. a two-tone handshake), which are kept as chosen. Skips emoji this Mac can't draw. |
| `groups: [EmojiGroup]`, `count: Int` | Groups in keyboard order; number of emoji offered. |
| `unicodeVersion`, `cldrVersion: String` | `"18.0"`, `"49.1"`. |
| `availableVersion: EmojiVersion` | Newest emoji version offered after filtering (17.0 on macOS 27.2). |

### `EmojiMatch` (struct)

`emoji: Emoji` and `string: String`, the text to display and insert, with the skin tone applied.

### `EmojiSection` (struct)

`group: EmojiGroup` and `matches: [EmojiMatch]`.

### `Emoji` (struct, `Hashable`, `Identifiable`, `Sendable`)

A base emoji without a skin tone. It's cheap: it points into the index and decodes text on access.

| Member | Example |
| --- | --- |
| `id: Int` | Position in keyboard order; stable for one data version. |
| `character: String` | `"👍"` (fully qualified, no tone) |
| `name: String` | `"thumbs up"`, `"flag: India"` (CLDR short name) |
| `keywords: [String]` | CLDR keywords plus EmojiKit aliases, lower-cased, with accents removed |
| `group: EmojiGroup`, `subgroup: String` | `People & Body`, `"hand-fingers-closed"` |
| `version: EmojiVersion` | `0.6` |
| `supportsSkinTones`, `isMultiPerson: Bool` | |
| `skinToneVariants: [SkinToneVariant]` | Only the forms this Mac can draw. Each has `tones: [SkinTone]` (one per person, or a single tone that applies to everyone), `string` and `version`. |
| `string(skinTone: SkinTone) -> String` | The same tone for everyone: 👍 + `.medium` → 👍🏽, 🤝 + `.light` → 🤝🏻, 🧑‍🤝‍🧑 + `.dark` → 🧑🏿‍🤝‍🧑🏿. Returns `character` when there is no such form. |
| `string(skinTones: [SkinTone]) -> String` | A tone per person: 🤝 + `[.light, .dark]` → 🫱🏻‍🫲🏿. Equal tones collapse into one. |

### `SkinTone` (enum, `Int` raw value 0–5, `Codable`)

`.none, .light, .mediumLight, .medium, .mediumDark, .dark`, plus `modifier` (U+1F3FB…) and `name`.
Persist `rawValue` for the settings.

### `EmojiAvailability` (enum)

| Case | Meaning |
| --- | --- |
| `.system` | Default. Only what the system emoji font draws, checked once per process (about 2 ms, most of it loading the font). |
| `.systemCached(in: URL)` | Same, but the answer goes into `emoji-support.json` in that directory and is reused until the OS build or data version changes. **Use this in the app.** |
| `.upTo(EmojiVersion)` | Fixed cap (tests, or a user setting). |
| `.all` | No filtering. |

How the check works: emoji support grows one Unicode version at a time with OS updates. So
EmojiKit doesn't test all ~3,900 sequences. It probes up to three emoji first introduced in each
version, newest first, and stops at the first version that renders. Single code points use a
direct glyph lookup in Apple Color Emoji. Sequences must lay out as one glyph from that font.
Skin-tone variants carry their own version (🤝 is 3.0, its tones 14.0), so they're filtered too.

### `EmojiRecents` (final class, `Sendable`)

| Member | What it does |
| --- | --- |
| `init(directory: URL, halfLife: TimeInterval = 7 days, capacity: Int = 100)` | Reads `directory/emoji-recents.json` if present. A missing or corrupt file starts empty. |
| `record(_ string: String, at: Date = now)`, `record(_ match: EmojiMatch)` | Counts one use and saves the file (atomic write). |
| `items(at: Date = now, limit:) -> [String]` | Strings, best first, each in the form last used. |
| `remove(_ string:)`, `clear()` | `clear()` also deletes the file. |

The ranking is frecency. Each use adds one point, and points halve every `halfLife`. So four uses
this morning beat one use a minute ago, and four uses a month ago lose to one today. Ties go to
the most recent. Skin-tone forms of one emoji share an entry.

## Search ranking

Queries and data are normalised the same way (`SearchText.normalize`). Case and accents are
folded ("Piñata" → "pinata"). `.` and `’` are dropped ("U.S." → "us", "d’Ivoire" → "divoire").
Other punctuation separates words, so `:tada:` → "tada" and `heart_eyes` → "heart eyes". `+` and
a leading `-1` are kept, so "+1" and "-1" work.

Best first:

1. The whole query equals the name ("thumbs up", "flag india", "cat"): score 1000.
2. The whole query equals a curated alias ("lol" → 😂, "+1" → 👍, "ok" → 👌, "heart" → ❤️, "tada" → 🎉): 950.
3. The name starts with the query ("thumbs" → 👍 👎, "thumbs u" → 👍): 900.
4. Otherwise every query word must match somewhere. Each word scores, best first: a whole word
   in the name (300, or 320 for the first word), the start of a word in the name (250/270), an
   alias (280/230/200), a keyword (exact 220, prefix 180, start of a word 150), and for words of
   three letters or more a substring of the name (80) or keywords (40). The emoji's score is the
   average. So "india flag" finds 🇮🇳 first, and an emoji matching only on keywords ranks below
   one whose name matches.

Ties go to the shorter name, then keyboard order. Aliases are hand-picked chat and
shortcode names for about 200 emoji, in `Sources/emojikit-generate/main.swift`, on top of CLDR's keywords (which
already include "lol", "+1", "haha" and so on).

## Performance

Measured with `swift run -c release emojikit-demo <query>` on this Apple Silicon Mac, macOS 27.2
(Rosetta for the x86_64 build), while other builds were running:

| Measure | Target | Measured |
| --- | --- | --- |
| Load, fresh process, `.systemCached` (cache present) | < 5 ms | 2.1–2.5 ms |
| Load, fresh process, `.system` (probes the font) | < 5 ms | 2.8–3.2 ms (~10 ms on the very first run after boot or build, with a cold disk and font cache) |
| Load, warm process (read + parse + filter) | | 0.25–0.3 ms median |
| Finding the resource bundle (first `Bundle.main` use) | | ~1 ms, already paid in an app |
| Query, any (single letter, multi-word, no match) | < 2 ms | 0.09–0.20 ms median, worst 0.29 ms |
| Empty-query `sections()` | | 0.06 ms |
| Resident memory of the index | < 1 MB | ~160 KB (`.all`); ~370 KB measured with `.systemCached`, which includes one-time Foundation set-up for JSON. The lookup table for `emoji(for:)`/recents adds ~210 KB, built on first use. |

Why it's cheap: the data file is memory-mapped, not copied. Each emoji is a 20-byte record of
offsets into it. Search scans the raw UTF-8 bytes, and strings are decoded only for the results
you read.

## Integrating into the app

- **The resource bundle.** SwiftPM puts the data in `EmojiKit_EmojiKit.bundle`. With
  `swift build`, it sits next to the executable. When a Makefile assembles the `.app`, copy that
  bundle into `OruCommand.app/Contents/Resources/`. `bundledDataURL` looks there, next to the
  executable, and beside a framework. It never traps; if the bundle is missing, `bundled()` throws
  `EmojiDataError.missingResource`. Alternatively, copy `emoji.tsv` anywhere and use
  `EmojiIndex(contentsOf:)`.
- Load the index once at launch, off the main thread, and keep it. Calling `search` on every
  keystroke on the main thread is fine.
- Pass the user's skin tone into every `search`, `sections` and `recentEmoji` call.
- Call `recents.record(match)` when an emoji is inserted or copied. It writes a small file.

## Data file

`Sources/EmojiKit/Resources/emoji.tsv` is UTF-8, one record per line, with tab-separated fields:

```
#unicode-emoji  18.0
#cldr           49.1
G  <group name>                                         (in order; index = position)
S  <group index>  <subgroup name>                       (in order)
E  <subgroup index>  <version>  <emoji>  <CLDR name>  <search name>  <keywords|…>  <aliases|…>  <variants>
```

`variants` is a space-separated list of `tones:version:string`. `tones` is one digit 1–5 per
person, or a single digit for "everyone": `1:1.0:👍🏻` and `15:14.0:🫱🏻‍🫲🏿`. Only fully-qualified
emoji are included. The Component group (bare skin-tone and hair swatches) is left out. Each skin-
tone variant is attached to its base by name: "man: light skin tone, red hair" → "man: red hair",
and "kiss: person, person, light skin tone, …" → "kiss".

### Updating the data

```sh
Scripts/update-emoji-data.sh 18.0.0 release-49-1   # Unicode version, CLDR git tag
```

This script is the only thing that downloads. It fetches `emoji-test.txt` from unicode.org,
CLDR's `annotations/en.xml` and `annotationsDerived/en.xml` from the `unicode-org/cldr` tag, and
the licence text. It prints their SHA-256 hashes, then runs the `emojikit-generate` target, which
works on local files only. The output is deterministic. Commit `emoji.tsv` and update the
versions in this README and in `DataTests`.

Hashes of the files behind the committed data:

```
8f3735cda1f92a779d78af67cf86066bb1f07143dc22f2ac29394d9bc57ab21a  emoji-test.txt (Unicode 18.0.0)
14d0e9bb5003c085250df4ac7bd7ba1e26d92e74174d7a3a2f42dc16e07fb155  annotations/en.xml (CLDR release-49-1)
a4a6c1a4c341d94179cb116623c5f44c47400a5bc55da483423ef7430ecf622e  annotationsDerived/en.xml (CLDR release-49-1)
```

## Development

```sh
swift build
swift test                                  # Swift Testing; works with the Command Line Tools alone
EMOJIKIT_FULL_TESTS=1 swift test            # also checks that every emoji is found by its own name (~40 s in debug)
swift run -c release emojikit-demo thumbs up
swift run -c release emojikit-demo --tone medium handshake
swift run -c release emojikit-demo --all --limit 5 lighthouse     # include emoji newer than this Mac
swift run -c release emojikit-demo                                # group summary for the empty query
```

The tests need no network, and they use `.all` or a fixed `.upTo` so results don't depend on the
Mac. Exception: `systemProbeIsPlausible` and `glyphCheck` check the real font.

## Licences

EmojiKit's code is MIT, like OruCommand. The data in `emoji.tsv` comes from Unicode data files,
© 1991–2026 Unicode, Inc., under the Unicode License v3. See [`UNICODE-LICENSE.txt`](UNICODE-LICENSE.txt).
Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other
countries.

No code from Tinycast (AGPL-3.0) was used or adapted.
