// Builds Sources/EmojiKit/Resources/emoji.tsv from local copies of the Unicode data files.
//
//   emojikit-generate <emoji-test.txt> <cldr annotations/en.xml> <cldr annotationsDerived/en.xml>
//                     <cldr version> <output path>
//
// It never downloads anything; Scripts/update-emoji-data.sh fetches the files and calls it.
// Output format is documented in README.md ("Data file").

import EmojiKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func warn(_ message: String) {
    FileHandle.standardError.write(Data("warning: \(message)\n".utf8))
}

let args = CommandLine.arguments
guard args.count == 6 else {
    fail("usage: emojikit-generate <emoji-test.txt> <annotations en.xml> <annotationsDerived en.xml> <cldr version> <output>")
}
let emojiTestPath = args[1], annotationsPath = args[2], derivedPath = args[3], cldrVersion = args[4], outputPath = args[5]

// MARK: - Curated aliases

/// Extra search terms CLDR doesn't have: common chat and shortcode names. Keys are emoji
/// strings (fully qualified); the generator warns if one is missing from the data.
let aliases: [String: [String]] = [
    "😀": ["grinning", "grin"], "😃": ["smiley"], "😄": ["smile", "happy"], "😁": ["grin", "beaming"],
    "😆": ["laughing", "satisfied", "xd"], "😅": ["sweat smile", "phew"], "🤣": ["rofl", "lmao"],
    "😂": ["lol", "joy", "haha"], "🙂": ["slight smile"], "🙃": ["upside down"], "😉": ["wink"],
    "😊": ["blush"], "😇": ["innocent", "angel"], "🥰": ["love", "adore"], "😍": ["heart eyes", "love"],
    "🤩": ["star struck", "wow"], "😘": ["kiss", "kissing heart", "mwah"], "😋": ["yum"],
    "😛": ["tongue"], "😜": ["wink tongue", "crazy"], "🤪": ["zany", "crazy"], "😝": ["tongue"],
    "🤑": ["money"], "🤗": ["hug", "hugs"], "🤭": ["oops"], "🤫": ["shh", "quiet", "secret"],
    "🤔": ["think", "thinking", "hmm"], "🫡": ["salute"], "🤐": ["zip", "zipper"],
    "🤨": ["raised eyebrow", "sus", "skeptical"], "😐": ["neutral", "meh"], "😑": ["expressionless"],
    "😶": ["no mouth"], "😏": ["smirk"], "😒": ["unamused"], "🙄": ["eye roll", "eyeroll"],
    "😬": ["grimace", "yikes", "awkward"], "😌": ["relieved"], "😔": ["pensive"], "😪": ["sleepy"],
    "🤤": ["drool"], "😴": ["sleep", "zzz", "tired"], "😷": ["mask", "sick"], "🤒": ["sick", "fever"],
    "🤢": ["nauseated", "gross"], "🤮": ["vomit", "puke"], "🥵": ["hot"], "🥶": ["cold", "freezing"],
    "🤯": ["mind blown", "exploding head"], "🥳": ["party", "celebrate", "birthday"],
    "😎": ["cool", "sunglasses"], "🤓": ["nerd", "geek"], "😕": ["confused"], "😟": ["worried"],
    "🙁": ["frown"], "☹️": ["frown", "sad"], "😮": ["wow", "surprised"], "😲": ["astonished", "shocked"],
    "😳": ["flushed", "embarrassed"], "🥺": ["pleading", "please", "puppy eyes"], "🥹": ["holding back tears"],
    "😨": ["fearful", "scared"], "😰": ["anxious"], "😥": ["sad relieved"], "😢": ["cry", "sad", "tear"],
    "😭": ["sob", "crying"], "😱": ["scream", "horror"], "😖": ["confounded"], "😣": ["persevere"],
    "😞": ["disappointed", "sad"], "😓": ["sweat"], "😩": ["weary"], "😫": ["tired"], "🥱": ["yawn", "bored"],
    "😤": ["triumph", "huff"], "😡": ["rage", "angry", "mad"], "😠": ["angry", "mad"],
    "🤬": ["cursing", "swearing"], "😈": ["devil", "evil"], "💀": ["skull", "dead", "dying"],
    "💩": ["poop", "shit", "poo"], "🤡": ["clown"], "👻": ["ghost", "boo"], "👽": ["alien"],
    "🤖": ["robot", "bot"], "🙈": ["see no evil"], "🙉": ["hear no evil"], "🙊": ["speak no evil"],
    "❤️": ["heart", "love", "red heart"], "💔": ["broken heart", "heartbreak"], "💯": ["100", "hundred", "perfect"],
    "💥": ["boom", "collision"], "💦": ["sweat drops"], "💨": ["dash"], "💤": ["zzz", "sleep"],
    "👋": ["wave", "hi", "hello", "bye"], "✋": ["hand", "raised hand", "stop"], "👌": ["ok", "okay", "ok hand"],
    "✌️": ["peace", "v"], "🤞": ["fingers crossed", "luck"], "🤘": ["rock", "metal", "horns"],
    "🤙": ["call me", "shaka"], "👈": ["point left"], "👉": ["point right"], "👆": ["point up"],
    "👇": ["point down"], "☝️": ["point up"], "👍": ["+1", "thumbsup", "like", "yes", "approve"],
    "👎": ["-1", "thumbsdown", "dislike", "no"], "✊": ["fist"], "👊": ["punch", "fist bump"],
    "👏": ["clap", "applause", "bravo"], "🙌": ["raised hands", "hooray", "praise"],
    "🫶": ["heart hands", "love"], "🙏": ["pray", "please", "thanks", "thank you", "namaste"],
    "💪": ["muscle", "strong", "flex"], "👀": ["eyes", "look", "looking"], "🧠": ["brain", "smart"],
    "🤷": ["shrug", "idk", "whatever"], "🤦": ["facepalm"], "🙇": ["bow", "sorry"],
    "🎉": ["tada", "party", "celebrate", "congrats", "hooray"], "🎊": ["confetti"], "🎂": ["birthday", "cake"],
    "🎁": ["gift", "present"], "🔥": ["fire", "lit", "hot"], "✨": ["sparkles", "magic", "shiny"],
    "⭐": ["star"], "🌟": ["glowing star"], "⚡": ["zap", "lightning"], "🌈": ["rainbow"],
    "☀️": ["sun", "sunny"], "🌙": ["moon"], "❄️": ["snow", "snowflake"], "☔": ["rain"],
    "🚀": ["rocket", "ship", "launch", "shipit"], "✅": ["done", "check", "yes", "tick"],
    "✔️": ["check", "tick"], "❌": ["x", "no", "cross", "wrong"], "❎": ["x"], "⚠️": ["warning", "caution"],
    "⛔": ["no entry", "stop"], "🚫": ["forbidden", "banned"], "❓": ["question"], "❗": ["exclamation", "important"],
    "💡": ["idea", "bulb", "tip"], "📌": ["pin", "pushpin"], "📎": ["paperclip", "attachment"],
    "🔗": ["link"], "🔒": ["lock", "locked", "secure"], "🔑": ["key", "password"], "🐛": ["bug"],
    "🐞": ["bug", "ladybug"], "🛠️": ["tools", "fix"], "🔧": ["wrench", "fix"], "⚙️": ["gear", "settings"],
    "📝": ["memo", "note", "write"], "📅": ["calendar", "date"], "⏰": ["alarm", "clock"],
    "⌛": ["hourglass", "wait"], "⏳": ["hourglass", "wait", "loading"], "📈": ["chart up", "growth", "stonks"],
    "📉": ["chart down"], "💰": ["money", "cash"], "💸": ["money", "spend"], "☕": ["coffee", "tea"],
    "🍺": ["beer"], "🍻": ["cheers", "beers"], "🥂": ["cheers", "toast"], "🍷": ["wine"], "🍕": ["pizza"],
    "🍔": ["burger"], "🌮": ["taco"], "🍣": ["sushi"], "🍩": ["donut", "doughnut"], "🍪": ["cookie"],
    "🐶": ["dog"], "🐱": ["cat"], "🦄": ["unicorn"], "🐐": ["goat", "greatest"],
    "💬": ["speech", "comment", "chat"], "👑": ["crown", "king", "queen"], "💎": ["gem", "diamond"],
    "🏆": ["trophy", "winner"], "🥇": ["gold", "first"], "🎯": ["target", "bullseye", "goal"],
    "🧐": ["monocle", "inspect"], "🫠": ["melting"], "🤌": ["pinched fingers", "chefs kiss"],
    "🖖": ["vulcan", "spock"], "🫂": ["hug", "hugs"], "🆗": ["ok", "okay"], "🆒": ["cool"], "🆕": ["new"],
    "🇺🇸": ["usa", "us", "america"], "🇬🇧": ["uk", "britain", "gb"], "🇮🇳": ["india", "bharat"],
    "🏳️‍🌈": ["pride", "lgbt", "lgbtq"],
]

// MARK: - emoji-test.txt

struct Variant {
    var tones: [Int]   // 1...5, one per person; a single entry means "every person has this tone"
    var version: String
    var string: String
}

struct Record {
    var string: String
    var subgroup: Int
    var version: String
    var testName: String
    var variants: [Variant] = []
}

guard let emojiTest = try? String(contentsOfFile: emojiTestPath, encoding: .utf8) else { fail("can't read \(emojiTestPath)") }

var unicodeVersion = ""
var groups: [String] = []
var subgroups: [(group: Int, name: String)] = []
var records: [Record] = []
var skippingComponents = false
var pendingVariants: [(name: String, variant: Variant)] = []

let toneNames = ["light skin tone": 1, "medium-light skin tone": 2, "medium skin tone": 3,
                 "medium-dark skin tone": 4, "dark skin tone": 5]

for line in emojiTest.split(separator: "\n", omittingEmptySubsequences: true) {
    if line.hasPrefix("# Version:") {
        unicodeVersion = line.dropFirst("# Version:".count).trimmingCharacters(in: .whitespaces)
        continue
    }
    if line.hasPrefix("# group:") {
        let name = line.dropFirst("# group:".count).trimmingCharacters(in: .whitespaces)
        skippingComponents = name == "Component"
        if !skippingComponents { groups.append(name) }
        continue
    }
    if line.hasPrefix("# subgroup:") {
        if !skippingComponents {
            subgroups.append((groups.count - 1, line.dropFirst("# subgroup:".count).trimmingCharacters(in: .whitespaces)))
        }
        continue
    }
    if line.hasPrefix("#") || skippingComponents { continue }
    // 1F44D 1F3FB ; fully-qualified # 👍🏻 E1.0 thumbs up: light skin tone
    let parts = line.split(separator: ";", maxSplits: 1)
    guard parts.count == 2 else { continue }
    let rest = parts[1]
    guard rest.trimmingCharacters(in: .whitespaces).hasPrefix("fully-qualified") else { continue }
    let scalars = parts[0].split(separator: " ").map { UInt32($0, radix: 16).flatMap(Unicode.Scalar.init)! }
    let string = String(String.UnicodeScalarView(scalars))
    guard let hash = rest.range(of: "# ") else { fail("bad line: \(line)") }
    let comment = rest[hash.upperBound...].split(separator: " ", maxSplits: 2)
    guard comment.count == 3, comment[1].hasPrefix("E") else { fail("bad comment: \(line)") }
    let version = String(comment[1].dropFirst())
    let name = String(comment[2])

    let modifiers = scalars.compactMap { (0x1F3FB...0x1F3FF).contains($0.value) ? Int($0.value - 0x1F3FA) : nil }
    if modifiers.isEmpty {
        records.append(Record(string: string, subgroup: subgroups.count - 1, version: version, testName: name))
    } else {
        let tones = Set(modifiers).count == 1 ? [modifiers[0]] : modifiers
        pendingVariants.append((name, Variant(tones: tones, version: version, string: string)))
    }
}
guard !unicodeVersion.isEmpty else { fail("no '# Version:' line in emoji-test.txt") }

// Attach each skin-tone variant to its base by name: drop the tone qualifiers from the
// variant's name ("man: light skin tone, red hair" → "man: red hair"); if no base has that
// name, use the part before the colon ("kiss: person, person, light skin tone, …" → "kiss").
let recordByName = Dictionary(records.enumerated().map { ($1.testName, $0) }, uniquingKeysWith: { a, _ in a })
for (name, variant) in pendingVariants {
    let colon = name.firstIndex(of: ":")
    let head = colon.map { String(name[..<$0]) } ?? name
    let qualifiers = colon.map { name[name.index(after: $0)...].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
    let kept = qualifiers.filter { toneNames[$0] == nil }
    let stripped = kept.isEmpty ? head : "\(head): \(kept.joined(separator: ", "))"
    guard let base = recordByName[stripped] ?? recordByName[head] else { fail("no base emoji for variant '\(name)'") }
    records[base].variants.append(variant)
}

// MARK: - CLDR annotations

final class AnnotationParser: NSObject, XMLParserDelegate {
    var names: [String: String] = [:]
    var keywords: [String: [String]] = [:]
    private var cp: String?
    private var isTTS = false
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        guard element == "annotation" else { return }
        cp = attributes["cp"]
        isTTS = attributes["type"] == "tts"
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if cp != nil { text += string } }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        guard element == "annotation", let key = cp else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isTTS {
            names[key] = value
        } else {
            keywords[key] = value.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        cp = nil
    }
}

let annotations = AnnotationParser()
for path in [annotationsPath, derivedPath] {
    guard let parser = XMLParser(contentsOf: URL(fileURLWithPath: path)) else { fail("can't read \(path)") }
    parser.delegate = annotations
    guard parser.parse() else { fail("can't parse \(path): \(parser.parserError?.localizedDescription ?? "?")") }
}

// MARK: - Output

func cldrKey(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value != 0xFE0F })) }

let byString = Dictionary(records.enumerated().map { ($1.string, $0) }, uniquingKeysWith: { a, _ in a })
for key in aliases.keys where byString[key] == nil { warn("alias key \(key) is not a fully-qualified base emoji") }

var out = """
# EmojiKit data, generated by emojikit-generate. Do not edit by hand.
# Sources: Unicode emoji-test.txt and Unicode CLDR annotations (en, annotationsDerived/en).
# Copyright © 1991-2026 Unicode, Inc. Licensed under the Unicode License v3; see UNICODE-LICENSE.txt.
#unicode-emoji\t\(unicodeVersion)
#cldr\t\(cldrVersion)

"""
for group in groups { out += "G\t\(group)\n" }
for subgroup in subgroups { out += "S\t\(subgroup.group)\t\(subgroup.name)\n" }

var missingNames = 0
for record in records {
    let key = cldrKey(record.string)
    var name = annotations.names[key] ?? annotations.names[record.string] ?? ""
    if name.isEmpty {
        missingNames += 1
        warn("no CLDR name for \(record.string) (\(record.testName)); using emoji-test name")
        name = record.testName
    }
    let searchName = SearchText.normalize(name)
    var seen = Set([searchName])
    let keywords = (annotations.keywords[key] ?? annotations.keywords[record.string] ?? [])
        .map(SearchText.normalize)
        .filter { !$0.isEmpty && seen.insert($0).inserted }
    let aliasTerms = (aliases[record.string] ?? []).map(SearchText.normalize).filter { !$0.isEmpty }
    let variants = record.variants.map { v in
        "\(v.tones.map(String.init).joined()):\(v.version):\(v.string)"
    }
    for field in [name, searchName] + keywords + aliasTerms where field.contains("\t") || field.contains("|") || field.contains("\n") {
        fail("field contains a separator: \(field)")
    }
    out += ["E", String(record.subgroup), record.version, record.string, name, searchName,
            keywords.joined(separator: "|"), aliasTerms.joined(separator: "|"), variants.joined(separator: " ")]
        .joined(separator: "\t") + "\n"
}

do {
    try out.write(toFile: outputPath, atomically: true, encoding: .utf8)
} catch {
    fail("can't write \(outputPath): \(error)")
}
let variantCount = records.reduce(0) { $0 + $1.variants.count }
print("Unicode emoji \(unicodeVersion), CLDR \(cldrVersion): \(records.count) emoji, \(variantCount) skin-tone variants, \(groups.count) groups, \(subgroups.count) subgroups, \(missingNames) without CLDR names → \(outputPath) (\(out.utf8.count) bytes)")
