import AppKit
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
    private var steps: [() -> Void] = []

    private static let rounds = 20
    private static let queries = ["saf", "vsc", "sys set", "term", "a", "wifi", "quit", "zzzz", "calc"]

    init(app: AppDelegate, output: String) {
        self.app = app
        self.output = output
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start() {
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
        app.panel.window.sendEvent(event)
        app.panel.flush()
        keyTimes.append((now - start) * 1000)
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
            "apps": app.index.apps.count,
            "panes": app.index.panes.count,
            "keystrokes": keyTimes.count,
            "pid": Int(getpid()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: output), options: .atomic)
        }
    }
}
