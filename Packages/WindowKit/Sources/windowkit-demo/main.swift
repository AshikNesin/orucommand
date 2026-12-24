import AppKit
import WindowKit

let usage = """
usage: windowkit-demo <command> [--pid PID]

  list                         actions with ids and default shortcuts
  trust                        whether this process is trusted for Accessibility
  screens                      displays in Accessibility coordinates
  frame                        the focused window's frame
  set-frame X Y W H            move the focused window to an exact frame (to put it back)
  <action-id> [<action-id>…]   apply one or more actions in turn (e.g. left-half left-half
                               to see cycling), printing frames and timings
  bench <action-id> [N]        apply an action N times (default 20) and report timings

Without --pid the system's focused window is used (when run from a terminal, that is the
terminal's own window). Accessibility coordinates: origin at the primary display's top-left.
"""

func fmt(_ r: CGRect) -> String {
    "x=\(Int(r.minX)) y=\(Int(r.minY)) w=\(Int(r.width)) h=\(Int(r.height))"
}

func ms(_ d: Duration) -> String {
    let c = d.components
    return String(format: "%.2f ms", Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
var pid: pid_t?
if let i = args.firstIndex(of: "--pid") {
    guard i + 1 < args.count, let p = pid_t(args[i + 1]) else { fail("--pid needs a number") }
    pid = p
    args.removeSubrange(i...(i + 1))
}
guard let command = args.first else { print(usage); exit(0) }

MainActor.assumeIsolated {
    let manager = WindowManager()
    do {
        switch command {
        case "help", "-h", "--help":
            print(usage)

        case "list":
            for d in WindowAction.catalogue {
                let id = d.id.padding(toLength: 22, withPad: " ", startingAt: 0)
                let name = d.displayName.padding(toLength: 26, withPad: " ", startingAt: 0)
                print("\(id) \(name) \(d.defaultShortcut)")
            }

        case "trust":
            let trusted = WindowManager.isTrusted()
            print(trusted ? "trusted" : "not trusted: grant Accessibility to the app that runs this (e.g. your terminal)")
            exit(trusted ? 0 : 2)

        case "screens":
            for s in WindowManager.currentScreens() {
                print("display \(s.id): frame \(fmt(s.frame))  visible \(fmt(s.visibleFrame))")
            }

        case "frame":
            print(fmt(try manager.focusedWindowFrame(pid: pid)))

        case "set-frame":
            let n = args.dropFirst().compactMap { Double($0) }
            guard n.count == 4 else { fail("set-frame needs X Y W H") }
            try manager.setFrame(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), pid: pid)
            print(fmt(try manager.focusedWindowFrame(pid: pid)))

        case "bench":
            guard args.count >= 2, let action = WindowAction(id: args[1]) else { fail("bench needs an action id") }
            let count = args.count >= 3 ? Int(args[2]) ?? 20 : 20
            let original = try manager.focusedWindowFrame(pid: pid)
            var times: [Duration] = []
            for _ in 0..<count {
                times.append(try manager.perform(action, pid: pid).duration)
                try manager.setFrame(original, pid: pid)
                manager.clearHistory()
            }
            times.sort()
            print("\(action.id) ×\(count): min \(ms(times.first!)), median \(ms(times[times.count / 2])), max \(ms(times.last!))")

        case "bench-geometry":
            // Times the pure layout step alone (no Accessibility needed).
            let screens = WindowManager.currentScreens()
            let frame = CGRect(x: 200, y: 150, width: 800, height: 500)
            let clock = ContinuousClock()
            let n = 100_000
            var sink: CGFloat = 0
            let elapsed = try clock.measure {
                for i in 0..<n {
                    let action = WindowAction.allCases[i % 16]  // skip the display moves
                    if action == .restore { continue }
                    sink += try WindowLayout.plan(action, windowFrame: frame, screens: screens, history: nil).target.width
                }
            }
            let c = (elapsed / n).components
            let us = Double(c.seconds) * 1e6 + Double(c.attoseconds) / 1e12
            print(String(format: "WindowLayout.plan: %.2f µs per call over %d calls", us, n) + (sink < 0 ? "!" : ""))

        default:
            let actions = args.map { id -> WindowAction in
                guard let a = WindowAction(id: id) else { fail("unknown action '\(id)'. Run 'list'.") }
                return a
            }
            for action in actions {
                let r = try manager.perform(action, pid: pid)
                print("\(action.id): \(fmt(r.previousFrame)) -> target \(fmt(r.targetFrame)) -> final \(fmt(r.finalFrame)) on display \(r.screenID) in \(ms(r.duration))")
            }
        }
    } catch let error as WindowError {
        fail("error: \(error.errorDescription ?? "\(error)")")
    } catch {
        fail("error: \(error)")
    }
}
