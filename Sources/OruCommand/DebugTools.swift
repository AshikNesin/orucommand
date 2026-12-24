#if DEBUG_TOOLS
import AppKit
import OruCommandCore

/// A scripted input driver for end-to-end testing, compiled only into `make testbuild`. It lets
/// a test type into the panel and read back what it shows without needing Accessibility
/// permission to post real key events. Never part of a normal or release build.
///
///     build/obj/dbg show            build/obj/dbg type saf
///     build/obj/dbg key return cmd  build/obj/dbg state /tmp/state.json
enum DebugTools {
    static let name = Notification.Name("io.nesin.OruCommand.debug")
    private static weak var app: AppDelegate?

    static func install(_ app: AppDelegate) {
        self.app = app
        DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { note in
            guard let command = note.object as? String else { return }
            run(command.split(separator: " ", maxSplits: 1).map(String.init))
        }
    }

    private static let keys: [String: UInt16] = [
        "return": Key.returnKey, "tab": Key.tab, "space": Key.space, "delete": Key.delete, "esc": Key.escape,
        "up": Key.up, "down": Key.down, "left": Key.left, "right": Key.right, "comma": Key.comma,
    ]

    private static func run(_ parts: [String]) {
        guard let app, let verb = parts.first else { return }
        let argument = parts.count > 1 ? parts[1] : ""
        switch verb {
        case "show": app.panel.show()
        case "hide": app.panel.hide()
        case "hotkey": app.hotKeys.simulatePress(argument.isEmpty ? ShortcutID.toggle : argument)
        case "type": for character in argument { send(String(character), keyCode: Key.usKeyCode(for: String(character)) ?? 0, flags: []) }
        case "key":
            let words = argument.split(separator: " ").map(String.init)
            guard let name = words.first else { return }
            var flags: NSEvent.ModifierFlags = []
            for word in words.dropFirst() {
                switch word {
                case "cmd": flags.insert(.command)
                case "opt": flags.insert(.option)
                case "ctrl": flags.insert(.control)
                case "shift": flags.insert(.shift)
                default: break
                }
            }
            let code = keys[name] ?? Key.usKeyCode(for: name) ?? UInt16(name) ?? 0
            let characters = name == "return" ? "\r" : name == "delete" ? "\u{7F}" : name == "tab" ? "\t" : name == "space" ? " " : name
            send(characters, keyCode: code, flags: flags)
        case "flags":
            var flags: NSEvent.ModifierFlags = []
            if argument.contains("cmd") { flags.insert(.command) }
            if argument.contains("opt") { flags.insert(.option) }
            if argument.contains("ctrl") { flags.insert(.control) }
            app.panel.window.modifiersHandler?(flags)
        case "appearance":
            NSApp.appearance = argument == "dark" ? NSAppearance(named: .darkAqua) : argument == "light" ? NSAppearance(named: .aqua) : nil
        case "settings": app.showSettings(tab: argument.isEmpty ? nil : argument)
        case "closesettings": NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }.forEach { $0.close() }
        case "record":
            // record <shortcut id> <stored combo, or "none">
            let words = argument.split(separator: " ").map(String.init)
            guard words.count == 2, let definition = app.registry.definition(words[0]) else { return }
            if let combo = KeyCombo(stored: words[1]) {
                if app.registry.problem(with: combo, for: definition.id) == nil { app.registry.set(combo, for: definition.id) }
            } else {
                app.registry.set(nil, for: definition.id)
            }
        case "resetshortcuts": app.registry.resetAll()
        case "pb":
            // pb text|url|file|concealed|transient <value>, pb image <width> <height>: a copy made by "another app"
            // on the test pasteboard.
            let words = argument.split(separator: " ", maxSplits: 1).map(String.init)
            let value = words.count > 1 ? words[1] : ""
            let pasteboard = Paster.pasteboard
            pasteboard.clearContents()
            switch words.first {
            case "text": pasteboard.setString(value, forType: .string)
            case "url":
                pasteboard.declareTypes([.URL, .string], owner: nil)
                pasteboard.setString(value, forType: .URL)
                pasteboard.setString(value, forType: .string)
            case "file": pasteboard.writeObjects([URL(fileURLWithPath: value) as NSURL])
            case "concealed", "transient":
                let marker = NSPasteboard.PasteboardType(words.first == "concealed" ? "org.nspasteboard.ConcealedType" : "org.nspasteboard.TransientType")
                pasteboard.declareTypes([.string, marker], owner: nil)
                pasteboard.setString(value, forType: .string)
                pasteboard.setData(Data(), forType: marker)
            case "source":
                // pb source <bundle id> <text>: a copy that names the app it came from.
                let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
                let marker = NSPasteboard.PasteboardType("org.nspasteboard.source")
                pasteboard.declareTypes([.string, marker], owner: nil)
                pasteboard.setString(parts.count > 1 ? parts[1] : "", forType: .string)
                pasteboard.setString(parts.first ?? "", forType: marker)
            case "image":
                let sizes = value.split(separator: " ").compactMap { Int($0) }
                let size = NSSize(width: sizes.first ?? 64, height: sizes.count > 1 ? sizes[1] : 64)
                let image = NSImage(size: size, flipped: false) { rect in
                    NSGradient(starting: .systemOrange, ending: .systemPurple)?.draw(in: rect, angle: 45)
                    return true
                }
                if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    pasteboard.setData(png, forType: .png)
                }
            default: break
            }
            _ = app.clipboard.history?.checkNow()
        case "snapwindow":
            // The Settings window (title bar included) drawn off screen, for when the screen can't be captured.
            guard let window = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }),
                  let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: argument))
        case "limited":
            // Through the Settings picker's own model when the window is open, as a click would.
            Preferences.shared.limitedMode = argument == "on"
        case "toolbar":
            // toolbar <n>: preferredContentSize and frame of the settings window, for checking it follows its content.
            break
        case "clearnow": app.clipboard.clear()
        case "clearconfirm":
            // Shows the real confirmation for a moment, then cancels it.
            let timer = Timer(timeInterval: 2.5, repeats: false) { _ in NSApp.abortModal() }
            RunLoop.main.add(timer, forMode: .common)
            app.clipboard.clearWithConfirmation()
        case "pref":
            // pref <key> <int|string>
            let words = argument.split(separator: " ", maxSplits: 1).map(String.init)
            guard words.count == 2 else { return }
            if let number = Int(words[1]) { UserDefaults.standard.set(number, forKey: words[0]) } else { UserDefaults.standard.set(words[1], forKey: words[0]) }
            app.clipboard.applySettings()
            app.emoji.mode.skinToneChanged()
        case "material":
            // material <name> [light tint alpha] [dark tint alpha]: for trying looks on screen.
            let words = argument.split(separator: " ").map(String.init)
            let materials: [String: NSVisualEffectView.Material] = [
                "popover": .popover, "menu": .menu, "hud": .hudWindow, "sidebar": .sidebar, "header": .headerView,
                "sheet": .sheet, "window": .windowBackground, "under": .underWindowBackground,
                "fullscreen": .fullScreenUI, "tooltip": .toolTip, "content": .contentBackground,
            ]
            guard let background = app.panel.window.contentView as? PanelBackgroundView else { return }
            if let name = words.first, let material = materials[name] { background.effect.material = material }
            if words.count == 3, let light = Double(words[1]), let dark = Double(words[2]) {
                background.tint.color = Palette.dynamic(light: NSColor.white.withAlphaComponent(light), dark: NSColor.black.withAlphaComponent(dark))
            }
        case "snapshot":
            // The panel drawn off screen onto a flat backdrop. The real blur only exists on screen,
            // so this is for checking layout and type, not the material.
            guard let view = app.panel.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let size = NSSize(width: view.bounds.width + 80, height: view.bounds.height + 80)
            let image = NSImage(size: size, flipped: false) { _ in
                (dark ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.62, alpha: 1)).setFill()
                NSRect(origin: .zero, size: size).fill()
                (dark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
                NSBezierPath(roundedRect: NSRect(x: 40, y: 40, width: view.bounds.width, height: view.bounds.height),
                             xRadius: Metrics.cornerRadius, yRadius: Metrics.cornerRadius).fill()
                rep.draw(in: NSRect(x: 40, y: 40, width: view.bounds.width, height: view.bounds.height))
                return true
            }
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: argument))
            }
        case "state":
            var state = app.panel.debugState()
            state["windows"] = NSApp.windows.filter(\.isVisible).map { ["title": $0.title, "number": $0.windowNumber, "frame": NSStringFromRect($0.frame)] }
            state["clashes"] = app.registry.clashes()
            state["shortcuts"] = Dictionary(uniqueKeysWithValues: app.registry.definitions.map { ($0.id, app.registry.combo(for: $0.id)?.display ?? "") })
            state["failedHotKeys"] = Array(app.hotKeys.failed)
            state["accessibility"] = Accessibility.isGranted
            state["toast"] = Toast.shared.lastMessage
            state["clipboardCount"] = (try? app.clipboard.history?.count()) ?? -1
            state["clipboardPaused"] = app.clipboard.isPaused
            state["pasteboard"] = ["string": Paster.pasteboard.string(forType: .string) ?? "",
                                   "types": (Paster.pasteboard.types ?? []).map(\.rawValue)]
            state["frontApp"] = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
            state["running"] = NSWorkspace.shared.runningApplications.compactMap(\.localizedName)
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: argument), options: .atomic)
            }
        default: break
        }
    }

    private static func send(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        guard let app, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: app.panel.window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode) else { return }
        (NSApp.keyWindow ?? app.panel.window).sendEvent(event)
    }
}
#endif
