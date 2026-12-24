// Demo: prints matches for a query plus load and per-query timings.
//
//   swift run -c release emojikit-demo thumbs up
//   swift run -c release emojikit-demo --tone medium flag india
//   swift run -c release emojikit-demo            (no query: group summary)

import EmojiKit
import Foundation

/// Physical footprint of this process (what Activity Monitor calls Memory), in bytes.
func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

func milliseconds(_ start: UInt64, _ end: UInt64) -> Double { Double(end - start) / 1_000_000 }

var args = Array(CommandLine.arguments.dropFirst())
var tone = SkinTone.none
var availability = EmojiAvailability.system
var limit = 20
while let flag = args.first, flag.hasPrefix("--") {
    args.removeFirst()
    switch flag {
    case "--tone":
        let names = ["none": SkinTone.none, "light": .light, "medium-light": .mediumLight, "medium": .medium,
                     "medium-dark": .mediumDark, "dark": .dark]
        guard let value = args.first.flatMap({ names[$0] }) else {
            print("--tone takes one of: \(names.keys.sorted().joined(separator: ", "))"); exit(2)
        }
        args.removeFirst(); tone = value
    case "--all": availability = .all
    case "--cache": availability = .systemCached(in: URL(fileURLWithPath: args.removeFirst()))
    case "--limit": limit = Int(args.removeFirst()) ?? limit
    default: print("usage: emojikit-demo [--tone <tone>] [--all] [--cache <dir>] [--limit n] [query…]"); exit(2)
    }
}
let query = args.joined(separator: " ")

let locateStart = DispatchTime.now().uptimeNanoseconds
guard let url = EmojiIndex.bundledDataURL else { print("emoji.tsv resource not found"); exit(1) }
let memoryBefore = footprint()
let loadStart = DispatchTime.now().uptimeNanoseconds
let index: EmojiIndex
do { index = try EmojiIndex(contentsOf: url, availability: availability) } catch { print(error); exit(1) }
let loadEnd = DispatchTime.now().uptimeNanoseconds

print("Loaded \(index.count) emoji (Unicode \(index.unicodeVersion), CLDR \(index.cldrVersion); offering up to \(index.availableVersion)) "
    + String(format: "in %.2f ms (+ %.2f ms to locate the resource bundle)", milliseconds(loadStart, loadEnd), milliseconds(locateStart, loadStart)))

let memoryAfterLoad = footprint()
_ = index.emoji(for: "👍")  // builds the lazy string → emoji table
let memoryAfterLookup = footprint()
print("Memory: index \((memoryAfterLoad - memoryBefore) / 1024) KB; + \((memoryAfterLookup - memoryAfterLoad) / 1024) KB once emoji(for:) has been used")

// Reloading in the same process shows the steady-state cost (file read + parse + filter).
var loads: [Double] = []
for _ in 0 ..< 50 {
    let start = DispatchTime.now().uptimeNanoseconds
    _ = try? EmojiIndex(contentsOf: url, availability: availability)
    loads.append(milliseconds(start, DispatchTime.now().uptimeNanoseconds))
}
loads.sort()
print(String(format: "Reload in a warm process: median %.2f ms, worst %.2f ms over %d runs", loads[loads.count / 2], loads.last!, loads.count))

if query.isEmpty {
    let start = DispatchTime.now().uptimeNanoseconds
    let sections = index.sections(skinTone: tone)
    let end = DispatchTime.now().uptimeNanoseconds
    for section in sections {
        print("\(section.group.name) (\(section.matches.count)): \(section.matches.prefix(limit).map(\.string).joined())")
    }
    print("Listing: \(String(format: "%.3f", milliseconds(start, end))) ms")
    exit(0)
}

// First query (cold) and the median of repeated runs (warm).
var start = DispatchTime.now().uptimeNanoseconds
let results = index.search(query, skinTone: tone, limit: limit)
let first = milliseconds(start, DispatchTime.now().uptimeNanoseconds)
var samples: [Double] = []
for _ in 0 ..< 200 {
    start = DispatchTime.now().uptimeNanoseconds
    _ = index.search(query, skinTone: tone, limit: limit)
    samples.append(milliseconds(start, DispatchTime.now().uptimeNanoseconds))
}
samples.sort()

for (rank, match) in results.enumerated() {
    let tones = match.emoji.supportsSkinTones ? (match.emoji.isMultiPerson ? "  [tones, multi-person]" : "  [tones]") : ""
    print(String(format: "%2d. ", rank + 1) + "\(match.string)  \(match.emoji.name)  (E\(match.emoji.version), \(match.emoji.group.name))\(tones)")
}
if results.isEmpty { print("No matches.") }
print(String(format: "Query \"%@\": first %.3f ms, median %.3f ms, worst %.3f ms over %d runs", query, first, samples[samples.count / 2], samples.last!, samples.count))
