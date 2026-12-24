import Foundation

/// A byte range inside the data blob.
struct Field {
    var start: UInt32 = 0
    var count: UInt32 = 0
}

/// One base emoji as offsets into the blob (20 bytes). Its fields sit back to back on one line,
/// so only the line's start and each field's end (relative to it) are stored. Strings are decoded
/// only when asked for.
struct Record {
    var start: UInt32
    var ends: (UInt16, UInt16, UInt16, UInt16, UInt16, UInt16)
    var subgroup: UInt16
    var version: UInt16   // major * 100 + minor

    /// `fields[first ..< first + 6]` are character, name, search name, keywords, aliases, variants.
    init(fields f: [Field], first: Int, subgroup: UInt16, version: UInt16) {
        let start = f[first].start
        func end(_ i: Int) -> UInt16 { UInt16(f[first + i].start + f[first + i].count - start) }
        self.start = start
        ends = (end(0), end(1), end(2), end(3), end(4), end(5))
        self.subgroup = subgroup
        self.version = version
    }

    private func field(from: UInt16?, to: UInt16) -> Field {
        let s = from.map { start + UInt32($0) + 1 } ?? start
        return Field(start: s, count: start + UInt32(to) - s)
    }

    var character: Field { field(from: nil, to: ends.0) }
    var name: Field { field(from: ends.0, to: ends.1) }
    var searchName: Field { field(from: ends.1, to: ends.2) }
    var keywords: Field { field(from: ends.2, to: ends.3) }
    var aliases: Field { field(from: ends.3, to: ends.4) }
    var variants: Field { field(from: ends.4, to: ends.5) }
}

public enum EmojiDataError: Error, CustomStringConvertible {
    case unreadable(URL, Error)
    case malformed(line: Int, reason: String)
    case missingResource

    public var description: String {
        switch self {
        case let .unreadable(url, error): return "Can't read emoji data at \(url.path): \(error)"
        case let .malformed(line, reason): return "Malformed emoji data at line \(line): \(reason)"
        case .missingResource: return "The bundled emoji.tsv resource is missing"
        }
    }
}

/// The parsed data file: the raw UTF-8 bytes plus a small table of offsets. Immutable.
final class EmojiStore: @unchecked Sendable {
    /// The file contents, usually memory-mapped: clean pages the system can drop and reload.
    let data: Data
    let records: [Record]
    let groupNames: [String]
    let subgroupNames: [String]
    let subgroupGroup: [UInt16]
    let unicodeVersion: String
    let cldrVersion: String

    init(data: Data) throws {
        var records: [Record] = []
        records.reserveCapacity(2048)
        var groupNames: [String] = []
        var subgroupNames: [String] = []
        var subgroupGroup: [UInt16] = []
        var unicodeVersion = "", cldrVersion = ""

        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let buffer = raw.bindMemory(to: UInt8.self)
            let end = buffer.count
            var lineStart = 0
            var lineNumber = 0
            // Up to 9 tab-separated fields per line.
            var fields = [Field](repeating: Field(), count: 9)
            while lineStart < end {
                lineNumber += 1
                var lineEnd = lineStart
                while lineEnd < end, buffer[lineEnd] != 0x0A { lineEnd += 1 }
                defer { lineStart = lineEnd + 1 }
                guard lineEnd > lineStart else { continue }

                var fieldCount = 0
                var fieldStart = lineStart
                var i = lineStart
                while i <= lineEnd {
                    if i == lineEnd || buffer[i] == 0x09 {
                        if fieldCount < fields.count {
                            fields[fieldCount] = Field(start: UInt32(fieldStart), count: UInt32(i - fieldStart))
                        }
                        fieldCount += 1
                        fieldStart = i + 1
                    }
                    i += 1
                }
                func string(_ f: Field) -> String {
                    String(decoding: UnsafeBufferPointer(rebasing: buffer[Int(f.start) ..< Int(f.start + f.count)]), as: UTF8.self)
                }

                switch buffer[lineStart] {
                case UInt8(ascii: "E"):
                    guard fieldCount == 9 else { throw EmojiDataError.malformed(line: lineNumber, reason: "expected 9 fields") }
                    guard let subgroup = parseInt(buffer, fields[1]), subgroup < subgroupNames.count else {
                        throw EmojiDataError.malformed(line: lineNumber, reason: "bad subgroup")
                    }
                    guard let version = parseVersion(buffer, fields[2]) else {
                        throw EmojiDataError.malformed(line: lineNumber, reason: "bad version")
                    }
                    guard fields[8].start + fields[8].count - fields[3].start < UInt32(UInt16.max) else {
                        throw EmojiDataError.malformed(line: lineNumber, reason: "line too long")
                    }
                    records.append(Record(fields: fields, first: 3, subgroup: UInt16(subgroup), version: version))
                case UInt8(ascii: "G"):
                    groupNames.append(string(fields[1]))
                case UInt8(ascii: "S"):
                    guard fieldCount == 3, let group = parseInt(buffer, fields[1]), group < groupNames.count else {
                        throw EmojiDataError.malformed(line: lineNumber, reason: "bad subgroup line")
                    }
                    subgroupGroup.append(UInt16(group))
                    subgroupNames.append(string(fields[2]))
                case UInt8(ascii: "#"):
                    if fieldCount == 2 {
                        let key = string(fields[0])
                        if key == "#unicode-emoji" { unicodeVersion = string(fields[1]) }
                        if key == "#cldr" { cldrVersion = string(fields[1]) }
                    }
                default:
                    throw EmojiDataError.malformed(line: lineNumber, reason: "unknown record type")
                }
            }
        }
        guard !records.isEmpty else { throw EmojiDataError.malformed(line: 0, reason: "no emoji") }
        self.data = data
        self.records = records
        self.groupNames = groupNames
        self.subgroupNames = subgroupNames
        self.subgroupGroup = subgroupGroup
        self.unicodeVersion = unicodeVersion
        self.cldrVersion = cldrVersion
    }

    /// Runs `body` with the file's bytes.
    func withBytes<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { try body($0.bindMemory(to: UInt8.self)) }
    }

    func string(_ field: Field) -> String {
        withBytes { buffer in
            String(decoding: UnsafeBufferPointer(rebasing: buffer[Int(field.start) ..< Int(field.start + field.count)]), as: UTF8.self)
        }
    }

    /// True when the field ends with U+FE0F (EF B8 8F).
    func endsWithVS16(_ field: Field) -> Bool {
        guard field.count >= 3 else { return false }
        let end = Int(field.start + field.count)
        return withBytes { $0[end - 3] == 0xEF && $0[end - 2] == 0xB8 && $0[end - 1] == 0x8F }
    }

    /// Splits a `|`-separated field.
    func list(_ field: Field) -> [String] {
        guard field.count > 0 else { return [] }
        return string(field).split(separator: "|").map(String.init)
    }

    /// Parses the variants field: `tones:version:string` entries separated by spaces.
    func variants(of record: Record) -> [(tones: [SkinTone], version: UInt16, string: String)] {
        guard record.variants.count > 0 else { return [] }
        return string(record.variants).split(separator: " ").compactMap { entry in
            let parts = entry.split(separator: ":", maxSplits: 2)
            guard parts.count == 3 else { return nil }
            let tones = parts[0].compactMap { $0.wholeNumberValue.flatMap(SkinTone.init(rawValue:)) }
            guard let version = EmojiVersion(String(parts[1]))?.encoded else { return nil }
            return (tones, version, String(parts[2]))
        }
    }
}

private func parseInt(_ buffer: UnsafeBufferPointer<UInt8>, _ field: Field) -> Int? {
    guard field.count > 0 else { return nil }
    var value = 0
    for i in Int(field.start) ..< Int(field.start + field.count) {
        let digit = Int(buffer[i]) - 48
        guard (0 ... 9).contains(digit) else { return nil }
        value = value * 10 + digit
    }
    return value
}

private func parseVersion(_ buffer: UnsafeBufferPointer<UInt8>, _ field: Field) -> UInt16? {
    var major = 0, minor = 0, seenDot = false, digits = 0
    for i in Int(field.start) ..< Int(field.start + field.count) {
        let c = buffer[i]
        if c == UInt8(ascii: ".") { if seenDot { return nil }; seenDot = true; continue }
        let digit = Int(c) - 48
        guard (0 ... 9).contains(digit) else { return nil }
        digits += 1
        if seenDot { minor = minor * 10 + digit } else { major = major * 10 + digit }
    }
    guard digits > 0, major < 600, minor < 100 else { return nil }
    return UInt16(major * 100 + minor)
}
