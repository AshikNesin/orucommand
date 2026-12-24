import Foundation

/// Text normalisation shared by the data generator and the search engine, so names and
/// keywords in the data file are folded exactly the way queries are.
///
/// Rules: case and diacritics are folded ("Piñata" → "piñata" → "pinata"); full stops and
/// apostrophes are dropped so "U.S." → "us" and "d’Ivoire" → "divoire"; letters, digits and
/// `+ # *` are word characters; a `-` is kept only when it starts a word and a digit follows
/// ("-1"); everything else separates words, and runs of separators collapse to one space.
package enum SearchText {
    package static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let scalars = Array(folded.unicodeScalars)
        var out = String.UnicodeScalarView()
        var needsSpace = false
        var atWordStart = true
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            switch scalar {
            case ".", "'", "\u{2019}", "\u{2018}", "\u{02BC}":
                continue
            case "+", "#", "*":
                break
            case "-":
                if atWordStart, index < scalars.count, CharacterSet.decimalDigits.contains(scalars[index]) {
                    break
                }
                needsSpace = !out.isEmpty
                atWordStart = true
                continue
            default:
                if !CharacterSet.alphanumerics.contains(scalar) {
                    needsSpace = !out.isEmpty
                    atWordStart = true
                    continue
                }
            }
            if needsSpace {
                out.append(" ")
                needsSpace = false
            }
            out.append(scalar)
            atWordStart = false
        }
        return String(out)
    }
}
