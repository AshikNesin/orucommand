import AppKit
import ClipboardKit
import OruCommandCore

/// Measures the PRD's speed budgets from inside the real app, for `make budgets`.
///
/// Started with `--budgets <file>`. It opens the panel with the hot key handler, types queries
/// through the same key path a keyboard uses, writes the timings as JSON and then leaves the app
/// idle so the script can sample its memory and CPU from outside.
final class BudgetsRun {
    private unowned let app: AppDelegate
    private let output: String
    private var showTimes: [Double] = []
    private var keyTimes: [Double] = []
    private var keyLog: [String] = []
    private var steps: [() -> Void] = []

    private static let rounds = 20
    private static let queries = ["saf", "vsc", "sys set", "term", "a", "wifi", "quit", "zzzz", "calc"]
    /// Typed inside each mode, after its keyword and Tab.
    private static let modeQueries: [(keyword: String, queries: [String])] = [
        ("clip", ["invoice", "http", "e", "zzzz"]),
        ("emoji", ["thumbs", "party", "flag india", "s"]),
        ("win", ["left", "third", "max"]),
    ]

    init(app: AppDelegate, output: String) {
        self.app = app
        self.output = output
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start(quick: Bool) {
        if quick {
            finish()
            exit(0)
        }
        // The same handler the hot key runs, timed from the key press to the frame being handed
        // to the window server.
        app.hotKeys.on(ShortcutID.toggle) { [unowned self] in
            let wasVisible = app.panel.isVisible
            app.panel.toggle()
            guard !wasVisible else { return }
            app.panel.flush()
            showTimes.append((now - app.hotKeys.lastPressTime) * 1000)
        }

        for _ in 0..<BudgetsRun.rounds {
            steps.append { [unowned self] in app.hotKeys.simulatePress(ShortcutID.toggle) }
            steps.append { [unowned self] in app.hotKeys.simulatePress(ShortcutID.toggle) }
        }
        for query in BudgetsRun.queries {
            steps.append { [unowned self] in if !app.panel.isVisible { app.panel.show() } }
            for character in query { steps.append { [unowned self] in type(String(character)) } }
            for _ in query { steps.append { [unowned self] in type("\u{7F}", keyCode: Key.delete) } }
        }
        for (keyword, queries) in BudgetsRun.modeQueries {
            steps.append { [unowned self] in
                app.panel.hide()
                app.panel.show()
            }
            for character in keyword { steps.append { [unowned self] in type(String(character)) } }
            steps.append { [unowned self] in type("\t", keyCode: Key.tab) }
            for query in queries {
                for character in query { steps.append { [unowned self] in type(String(character)) } }
                for _ in query { steps.append { [unowned self] in type("\u{7F}", keyCode: Key.delete) } }
            }
        }
        steps.append { [unowned self] in app.panel.hide() }
        steps.append { [unowned self] in finish() }
        steps.reverse()
        next()
    }

    private func next() {
        guard let step = steps.popLast() else { return }
        step()
        // A pause between steps, so each one starts from rest as a real key press does.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.next() }
    }

    private func type(_ characters: String, keyCode: UInt16? = nil) {
        let code = keyCode ?? Key.usKeyCode(for: characters) ?? 0
        let start = now
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: start,
                                           windowNumber: app.panel.window.windowNumber, context: nil,
                                           characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: code) else { return }
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
        let cpu0 = cpu()
        app.panel.window.sendEvent(event)
        let t1 = now
        app.panel.window.displayIfNeeded()
        let t2 = now
        CATransaction.flush()
        let t3 = now
        keyTimes.append((now - start) * 1000)
        keyLog.append(String(format: "%.1f (send %.1f display %.1f flush %.1f cpu %.1f) %@ '%@'", (t3 - start) * 1000,
                             (t1 - start) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000, cpu() - cpu0, app.panel.mode.id, app.panel.query))
    }

    private func finish() {
        func summary(_ values: [Double]) -> [String: Double] {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return [:] }
            return ["first": values[0], "median": sorted[sorted.count / 2],
                    "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], "max": sorted[sorted.count - 1]]
        }
        let frame = 1000.0 / Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        let result: [String: Any] = [
            "ready_ms": (app.readyAfter ?? 0) * 1000,
            "show_ms": summary(showTimes),
            "key_ms": summary(keyTimes),
            "frame_ms": frame,
            "launch_marks": app.launchMarks,
            "show_log": showTimes.map { ($0 * 10).rounded() / 10 },
            "key_log": keyLog,
            "apps": app.index.apps.count,
            "panes": app.index.panes.count,
            "keystrokes": keyTimes.count,
            "clips": (try? app.clipboard.history?.count()) ?? 0,
            "pid": Int(getpid()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
    }

    // MARK: A full clipboard history to measure against

    /// A pasteboard that only this process sees, so seeding never touches the real clipboard.
    private final class ScriptedPasteboard: PasteboardSource {
        var changeCount = 0
        var text = ""
        func types() -> [String] { [PasteboardTypes.plainText] }
        func string(forType type: String) -> String? { type == PasteboardTypes.plainText ? text : nil }
        func data(forType type: String) -> Data? { type == PasteboardTypes.plainText ? Data(text.utf8) : nil }
        func fileURLs() -> [URL] { [] }
        func write(items: [[String: Data]]) -> Int { changeCount += 1; return changeCount }
    }

    /// Every made-up item comes from the same made-up app, whatever is in front on the real Mac.
    private final class ScriptedApps: SourceAppProvider {
        func frontmostApp() -> SourceApp? { SourceApp(bundleID: "com.example.notes", name: "Notes") }
        func app(bundleID: String) -> SourceApp { SourceApp(bundleID: bundleID, name: nil) }
    }

    static func seedClipboard(count: Int, directory: URL) {
        let pasteboard = ScriptedPasteboard()
        guard let history = try? ClipboardHistory(directory: directory, pasteboard: pasteboard, apps: ScriptedApps()) else { return }
        let words = ["invoice", "meeting", "https://example.com/docs", "release", "budget", "panel", "swift", "window",
                     "thanks", "address", "password hint", "todo", "lorem ipsum dolor sit amet", "42", "function"]
        for index in 0..<count {
            pasteboard.text = "\(words[index % words.count]) \(index): \(words[(index * 7 + 3) % words.count]) "
                + String(repeating: "note ", count: index % 40)
            pasteboard.changeCount += 1
            history.checkNow()
        }
    }
}
