// clipboardkit-demo: proves ClipboardKit works and measures it.
//
// Writes its database only to a fresh temporary folder, which it deletes on exit (also on
// Ctrl-C). Never prints clipboard contents: only kinds, sizes, source apps and outcomes.
//
//   clipboardkit-demo monitor [seconds]   watch the real pasteboard and report what would be recorded
//   clipboardkit-demo selftest            end-to-end check on a private named pasteboard
//   clipboardkit-demo privacy             report the pasteboard access state and try one read
//   clipboardkit-demo bench [items] [--long]  search timings over synthetic history (no real pasteboard)
//   clipboardkit-demo idle-cpu [seconds]  CPU used by the monitor while nothing is copied

import AppKit
import ClipboardKit
import Foundation

// MARK: Temp folder that never outlives the process

let tempRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("clipboardkit-demo-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)",
                            isDirectory: true)

func removeTemp() {
    try? FileManager.default.removeItem(at: tempRoot)
}

atexit { removeTemp() }
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig) { _ in
        removeTemp()
        _exit(130)
    }
}

func log(_ s: String) {
    FileHandle.standardOutput.write(Data((s + "\n").utf8))
}

func describe(_ state: PasteboardAccessState) -> String {
    switch state {
    case .notApplicable: return "notApplicable (macOS < 15.4)"
    case .default: return "default (never prompted; next programmatic read may alert)"
    case .ask: return "ask"
    case .alwaysAllow: return "alwaysAllow"
    case .alwaysDeny: return "alwaysDeny"
    case .unknown(let raw): return "unknown(\(raw))"
    }
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func secs(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return secs(usage.ru_utime) + secs(usage.ru_stime)
}

/// Runs the main run loop (keeps NSWorkspace's frontmost app current) for `seconds`.
func runMainLoop(seconds: Double) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.5)))
    }
}

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "help"
let number = args.dropFirst().first.flatMap(Double.init)

switch command {
case "monitor":
    let seconds = number ?? 30
    let history = try ClipboardHistory(directory: tempRoot)
    let state = history.pasteboardAccess
    log("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    log("pasteboard access state: \(describe(state))")
    log("history folder (temporary): \(tempRoot.path)")
    log("watching for \(Int(seconds)) s; copy things in other apps. Contents are not printed.")
    let observer = NotificationCenter.default.addObserver(
        forName: ClipboardHistory.didChangeNotification, object: history, queue: .main
    ) { note in
        guard let change = note.userInfo?[ClipboardHistory.changeKey] as? ClipboardChange else { return }
        switch change {
        case .added(let id), .movedToTop(let id):
            if let item = try? history.item(id) {
                let size: String
                switch item.content {
                case .text(let t, let rtf): size = "\(t.count) chars\(rtf == nil ? "" : " + rtf")"
                case .link(let l): size = "\(l.count) chars"
                case .image(_, let w, let h): size = "\(w)x\(h) px, thumbnail \(item.row.thumbnailURL != nil)"
                case .files(let urls): size = "\(urls.count) file(s)"
                }
                let verb: String = { if case .added = change { return "recorded" } else { return "moved to top" } }()
                log("  \(verb) #\(id): \(item.row.kind), \(size), from \(item.row.sourceApp.bundleID ?? "?")")
            }
        default:
            log("  change: \(change)")
        }
    }
    // Drive checks from the main loop too, so skipped outcomes can be reported.
    history.settings.pollInterval = 0.5
    let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
        let outcome = history.checkNow()
        switch outcome {
        case .unchanged, .recorded, .movedToTop: break
        default: log("  \(outcome)")
        }
    }
    timer.tolerance = 0.25
    RunLoop.main.add(timer, forMode: .common)
    runMainLoop(seconds: seconds)
    timer.invalidate()
    NotificationCenter.default.removeObserver(observer)
    log("items in temporary history: \(try history.count()); access state now: \(describe(history.pasteboardAccess))")

case "privacy":
    let pb = NSPasteboard.general
    log("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    log("accessBehavior before reading: \(describe(SystemPasteboard(pb).accessState))")
    log("changeCount: \(pb.changeCount)")
    let types = pb.types ?? []
    log("types readable: \(types.count) type(s)")
    if #available(macOS 15.4, *) {
        let sem = DispatchSemaphore(value: 0)
        let box = NSPasteboard.general
        Task.detached {
            do {
                let found = try await box.detectedPatterns(for: [\.probableWebURL, \.number])
                log("detectedPatterns (no alert by design): \(found.count) pattern(s) matched")
            } catch {
                log("detectedPatterns failed: \(error)")
            }
            sem.signal()
        }
        let giveUp = Date().addingTimeInterval(5)
        while sem.wait(timeout: .now()) == .timedOut {
            if Date() > giveUp { log("detectedPatterns: no answer within 5 s"); break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }
    let start = Date()
    let string = pb.string(forType: .string)
    let elapsed = Date().timeIntervalSince(start)
    log("string(forType:) returned \(string == nil ? "nil" : "a value (\(string!.count) chars)") in \(String(format: "%.0f", elapsed * 1000)) ms")
    log("accessBehavior after reading: \(describe(SystemPasteboard(pb).accessState))")

case "bench":
    final class MemoryPasteboard: PasteboardSource {
        var changeCount = 0
        var item: [String: Data] = [:]
        func types() -> [String] { Array(item.keys) }
        func string(forType type: String) -> String? { item[type].flatMap { String(data: $0, encoding: .utf8) } }
        func data(forType type: String) -> Data? { item[type] }
        func fileURLs() -> [URL] { [] }
        @discardableResult func write(items: [[String: Data]]) -> Int { item = items.first ?? [:]; changeCount += 1; return changeCount }
    }
    final class OneApp: SourceAppProvider {
        func frontmostApp() -> SourceApp? { SourceApp(bundleID: "com.example.app", name: "Example") }
        func app(bundleID: String) -> SourceApp { SourceApp(bundleID: bundleID, name: nil) }
    }
    let count = Int(number ?? 500)
    // --long: every item is ~40 KB, the worst case (search reads the first 8 KB of each).
    let allLong = args.contains("--long")
    let pb = MemoryPasteboard()
    let history = try ClipboardHistory(directory: tempRoot, settings: ClipboardSettings(maxItems: count),
                                       pasteboard: pb, apps: OneApp())
    var words = ["invoice", "meeting", "password", "swift", "deploy", "kubernetes", "recipe", "travel",
                 "Crème", "brûlée", "naïve", "résumé", "the", "quick", "brown", "fox"]
    var rng = SystemRandomNumberGenerator()
    let insertStart = Date()
    for i in 0..<count {
        words.shuffle(using: &rng)
        // Mostly short clips, some long ones (a few KB up to ~40 KB).
        let filler = (allLong || i % 25 == 0) ? String(repeating: "lorem ipsum dolor sit amet ", count: 1500)
                                 : String(repeating: "lorem ipsum ", count: i % 30)
        pb.write(items: [[PasteboardTypes.plainText: Data("\(words.prefix(5).joined(separator: " ")) #\(i) \(filler)".utf8)]])
        history.checkNow()
    }
    let insertTime = Date().timeIntervalSince(insertStart)
    log("inserted \(try history.count()) items in \(String(format: "%.0f", insertTime * 1000)) ms (\(String(format: "%.2f", insertTime * 1000 / Double(count))) ms each, including pruning)")
    let queries = ["", "s", "sw", "swi", "swif", "swift", "swift d", "swift de", "swift dep", "swift deploy",
                   "creme", "brulee", "zzzz", "lorem", "#499", "amet"]
    var samples: [Double] = []
    for _ in 0..<50 {
        for q in queries {
            let t0 = DispatchTime.now().uptimeNanoseconds
            _ = try history.search(q, limit: 500)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
    }
    samples.sort()
    func pct(_ p: Double) -> Double { samples[min(samples.count - 1, Int(Double(samples.count) * p))] }
    log(String(format: "search over %d items, %d queries: median %.3f ms, p95 %.3f ms, p99 %.3f ms, max %.3f ms",
               count, samples.count, pct(0.5), pct(0.95), pct(0.99), samples.last!))
    for q in ["", "swift", "zzzz", "amet"] {
        var best = Double.infinity
        var n = 0
        for _ in 0..<20 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            n = try history.search(q, limit: 500).count
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        }
        log(String(format: "  %-8@ -> %3d rows, best %.3f ms", "\"\(q)\"" as NSString, n, best))
    }
    let size = (try? FileManager.default.attributesOfItem(atPath: tempRoot.appendingPathComponent("clipboard.sqlite").path)[.size] as? Int) ?? 0
    log("database size: \(size / 1024) KB")

case "idle-cpu":
    let seconds = number ?? 60
    let history = try ClipboardHistory(directory: tempRoot)
    history.startMonitoring()
    log("monitoring with poll interval \(history.settings.pollInterval) s for \(Int(seconds)) s; do not copy anything")
    runMainLoop(seconds: 2) // settle
    let cpu0 = cpuSeconds()
    let wall0 = Date()
    runMainLoop(seconds: seconds)
    let cpu = cpuSeconds() - cpu0
    let wall = Date().timeIntervalSince(wall0)
    history.stopMonitoring()
    log(String(format: "CPU %.4f s over %.1f s wall = %.4f%% of one core (%.1f ms CPU per minute)",
               cpu, wall, cpu / wall * 100, cpu / wall * 60_000))
    log("items recorded: \(try history.count())")

case "selftest":
    // End-to-end through NSPasteboard and SystemPasteboard, on a private uniquely named
    // pasteboard, so the user's clipboard is neither read nor changed.
    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    var failures = 0
    func expect(_ ok: Bool, _ message: String) {
        log((ok ? "PASS " : "FAIL ") + message)
        if !ok { failures += 1 }
    }
    let history = try ClipboardHistory(directory: tempRoot, settings: ClipboardSettings(pollInterval: 0.2),
                                       pasteboard: SystemPasteboard(pb))
    pb.clearContents(); pb.setString("selftest text", forType: .string)
    let first = history.checkNow()
    guard case .recorded(let textID) = first else { expect(false, "text recorded (\(first))"); exit(1) }
    expect(true, "text recorded")

    pb.clearContents()
    pb.setString("hunter2", forType: .string)
    pb.setData(Data(), forType: NSPasteboard.PasteboardType(PasteboardTypes.concealed))
    expect(history.checkNow() == .skippedConcealed, "concealed item skipped")

    pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: "/System/Library") as NSURL])
    if case .recorded(let id) = history.checkNow(), let item = try history.item(id) {
        expect(item.row.kind == .file && item.content == .files([URL(fileURLWithPath: "/System/Library")]), "file URL recorded")
    } else { expect(false, "file URL recorded") }

    let ctx = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
    let tiff = NSBitmapImageRep(cgImage: ctx.makeImage()!).tiffRepresentation!
    pb.clearContents(); pb.setData(tiff, forType: .tiff)
    if case .recorded(let id) = history.checkNow(), let item = try history.item(id) {
        let thumbOK = item.row.thumbnailURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        expect(item.row.preview == "Image 640 × 480" && thumbOK, "TIFF image recorded as PNG with thumbnail")
    } else { expect(false, "image recorded") }

    pb.clearContents(); pb.setString("selftest text", forType: .string)
    expect(history.checkNow() == .movedToTop(textID), "duplicate moved to top")

    pb.clearContents(); pb.setString("something else", forType: .string)
    history.checkNow()
    try history.copyToPasteboard(textID)
    expect(pb.string(forType: .string) == "selftest text", "copy back puts text on the pasteboard")
    expect(history.checkNow() == .unchanged, "own write not recorded again")
    expect(try history.search().first?.id == textID, "copied-back item is at the top")

    let before = try history.count()
    history.startMonitoring()
    pb.clearContents(); pb.setString("seen by the timer", forType: .string)
    let deadline = Date().addingTimeInterval(3)
    while try history.count() == before, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    history.stopMonitoring()
    expect(try history.count() == before + 1, "background timer recorded a copy")
    expect(try history.search("timer").count == 1, "search finds it")
    log(failures == 0 ? "selftest passed" : "selftest: \(failures) failure(s)")
    removeTemp()
    exit(failures == 0 ? 0 : 1)

default:
    log("usage: clipboardkit-demo monitor [seconds] | selftest | privacy | bench [items] | idle-cpu [seconds]")
}
removeTemp()
