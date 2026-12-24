import AppKit
import OruCommandCore
import SwiftUI

/// The user's settings, in the app's own defaults. Nothing here leaves the Mac.
final class Preferences: ShortcutStorage {
    static let shared = Preferences()
    let defaults = UserDefaults.standard

    func loadShortcuts() -> [String: String] {
        defaults.dictionary(forKey: "shortcuts") as? [String: String] ?? [:]
    }

    func saveShortcuts(_ overrides: [String: String]) {
        defaults.set(overrides, forKey: "shortcuts")
    }

    var showsMenuBarIcon: Bool {
        get { defaults.bool(forKey: "showsMenuBarIcon") }
        set { defaults.set(newValue, forKey: "showsMenuBarIcon") }
    }

    /// For a Mac where the user can't allow Accessibility (a managed work laptop). Everything that
    /// needs it is left out: window management is hidden and Return copies instead of pasting.
    var limitedMode: Bool {
        get { defaults.bool(forKey: "limitedMode") }
        set {
            defaults.set(newValue, forKey: "limitedMode")
            NotificationCenter.default.post(name: Preferences.limitedModeChanged, object: nil)
        }
    }

    static let limitedModeChanged = Notification.Name("io.nesin.OruCommand.limitedModeChanged")

    var hasLaunchedBefore: Bool {
        get { defaults.bool(forKey: "hasLaunchedBefore") }
        set { defaults.set(newValue, forKey: "hasLaunchedBefore") }
    }
}

/// Launch options. All are for development and the budgets script; a normal launch has none.
struct LaunchOptions {
    /// Where the app keeps its data instead of ~/Library/Application Support/OruCommand.
    var dataDirectory: URL?
    /// Run the performance measurements, write them to this file as JSON, then idle.
    var budgetsOutput: String?
    /// With `--budgets`: write only the time to ready, then quit.
    var budgetsQuick = false
    /// Fill the clipboard history in the data folder with this many made-up items, then quit.
    var seedClipboard: Int?
    /// Use a private named pasteboard instead of the real clipboard, so tests never touch it.
    var pasteboardName: String?
    /// Don't show the panel when the app starts.
    var startsHidden = false

    init(arguments: [String] = CommandLine.arguments) {
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--data-dir": dataDirectory = iterator.next().map { URL(fileURLWithPath: $0, isDirectory: true) }
            case "--budgets": budgetsOutput = iterator.next()
            case "--budgets-quick": budgetsQuick = true
            case "--seed-clipboard": seedClipboard = iterator.next().flatMap { Int($0) }
            case "--pasteboard": pasteboardName = iterator.next()
            case "--hidden": startsHidden = true
            default: break
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let options = LaunchOptions()
    private(set) var registry: ShortcutRegistry!
    private(set) var hotKeys: HotKeyCenter!
    private(set) var panel: PanelController!
    private(set) var launcher: LauncherMode!
    private(set) var index = AppIndex()
    private(set) var clipboard: ClipboardFeature!
    private(set) var emoji: EmojiFeature!
    private(set) var windows: WindowFeature!
    private var settings: SettingsWindowController?
    private var statusItem: NSStatusItem?
    private var budgets: BudgetsRun?
    /// When the app index was loaded and the hot key was live, in seconds since the process started.
    private(set) var readyAfter: TimeInterval?
    /// Where the launch time went, in milliseconds since the process started. For the budgets script.
    private(set) var launchMarks: [String: Double] = [:]

    private func mark(_ name: String) {
        launchMarks[name] = Date().timeIntervalSince(AppDelegate.processStart) * 1000
    }

    var dataDirectory: URL {
        options.dataDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OruCommand", isDirectory: true)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        mark("1 app started")
        let launchedAtLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem

        if let count = options.seedClipboard {
            BudgetsRun.seedClipboard(count: count, directory: dataDirectory.appendingPathComponent("Clipboard", isDirectory: true))
            exit(0)
        }
        if let name = options.pasteboardName { Paster.pasteboard = NSPasteboard(name: NSPasteboard.Name(name)) }
        KeyCombo.installLayoutNames()
        registry = ShortcutRegistry(storage: Preferences.shared)
        registry.register(AppDelegate.shellShortcuts + ClipboardFeature.shortcuts + EmojiFeature.shortcuts + WindowFeature.shortcuts)

        launcher = LauncherMode(index: index, store: UsageStore(directory: dataDirectory))
        launcher.add(shellCommands())
        panel = PanelController(registry: registry, root: launcher)
        panel.onOpenSettings = { [weak self] in self?.showSettings() }
        panel.onPick = { [weak self] query, item, mode in
            if mode === self?.launcher { self?.launcher.recordPick(query: query, item: item) }
        }

        hotKeys = HotKeyCenter(registry: registry)
        hotKeys.on(ShortcutID.toggle) { [weak self] in self?.panel.toggle() }

        // The three features plug in here: each brings a mode, commands and shortcuts.
        clipboard = ClipboardFeature(app: self)
        emoji = EmojiFeature(app: self)
        windows = WindowFeature(app: self)
        for (mode, shortcut) in [(clipboard.mode, ShortcutID.clipboardOpen), (emoji.mode, ShortcutID.emojiOpen),
                                 (windows.mode, ShortcutID.windowOpen)] as [(PanelMode, String)] {
            panel.register(mode)
            hotKeys.on(shortcut) { [weak self] in self?.panel.toggle(in: mode) }
        }
        windows.registerHotKeys(hotKeys)
        // In limited mode the window shortcuts aren't registered at all, so the keys stay free for other apps.
        hotKeys.isEnabled = { id in !(Preferences.shared.limitedMode && WindowFeature.owns(shortcut: id)) }
        NotificationCenter.default.addObserver(forName: Preferences.limitedModeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.hotKeys.apply()
            if self?.panel.isVisible == true { self?.panel.hide() }
        }
        launcher.add(clipboard.commands() + emoji.commands() + windows.commands())
        hotKeys.apply()

        NSApp.mainMenu = AppDelegate.mainMenu()
        updateStatusItem()
        #if DEBUG_TOOLS
        DebugTools.install(self)
        #endif

        mark("2 panel and hot keys set up")
        index.start { [self] in
            mark("3 apps indexed")
            launcher.prepare()
            mark("4 ready")
            readyAfter = Date().timeIntervalSince(AppDelegate.processStart)
            // Right after, so it costs the launch nothing: the emoji data, and everything a first
            // open or a first key press would otherwise set up.
            DispatchQueue.main.async { [self] in
                // The first permission check talks to the system and takes tens of milliseconds.
                _ = Accessibility.isGranted
                emoji.mode.load()
                panel.prewarm()
            }
            if let output = options.budgetsOutput {
                budgets = BudgetsRun(app: self, output: output)
                // Started a moment later so the emoji data is in, as it is whenever a person types.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in budgets?.start(quick: options.budgetsQuick) }
            } else if !launchedAtLogin, !options.startsHidden {
                // Opened by hand: show the panel, since there is no Dock or menu bar icon to find.
                panel.show()
            }
            Preferences.shared.hasLaunchedBefore = true
        }
    }

    /// Opening the app again while it runs (from Finder or Spotlight) shows the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if settings?.window?.isVisible != true { panel.show() }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Shortcuts and commands of the shell

    static let shellShortcuts: [ShortcutDefinition] = [
        .init(id: ShortcutID.toggle, title: "Show OruCommand", group: "General", scope: .global,
              defaultCombo: KeyCombo(Key.space, .option)),
        .init(id: ShortcutID.secondAction, title: "Second action", group: "In the panel", scope: .panel,
              defaultCombo: KeyCombo(Key.returnKey, .command)),
        .init(id: ShortcutID.pickRow, title: "Pick a row", group: "In the panel", scope: .panel, kind: .rowPicker,
              defaultCombo: KeyCombo(Key.digits[0], .command)),
        .init(id: ShortcutID.settings, title: "Open Settings", group: "In the panel", scope: .panel,
              defaultCombo: KeyCombo(Key.comma, .command)),
        .init(id: ShortcutID.run, title: "Run the selected row", group: "Always", scope: .panel,
              defaultCombo: KeyCombo(Key.returnKey), isFixed: true),
        .init(id: ShortcutID.moveUp, title: "Move up", group: "Always", scope: .panel,
              defaultCombo: KeyCombo(Key.up), isFixed: true),
        .init(id: ShortcutID.moveDown, title: "Move down", group: "Always", scope: .panel,
              defaultCombo: KeyCombo(Key.down), isFixed: true),
        .init(id: ShortcutID.close, title: "Close the panel", group: "Always", scope: .panel,
              defaultCombo: KeyCombo(Key.escape), isFixed: true),
    ]

    private func shellCommands() -> [Command] {
        [
            Command(id: "settings", title: "OruCommand Settings", aliases: ["Preferences", "Shortcuts"],
                    symbol: "gearshape", actionTitle: "Open") { [weak self] _ in self?.showSettings() },
            Command(id: "quit", title: "Quit OruCommand", aliases: ["Exit"], symbol: "power", actionTitle: "Quit") { _ in
                NSApp.terminate(nil)
            },
        ]
    }

    // MARK: Settings window, menus

    func showSettings(tab: String? = nil) {
        if settings == nil { settings = SettingsWindowController(app: self) }
        settings?.show(tab: tab)
    }

    /// Settings panes that features add after General and Shortcuts.
    func extraSettingsPanes() -> [SettingsPaneDescription] {
        [
            SettingsPaneDescription(id: "clipboard", title: "Clipboard", symbol: "doc.on.clipboard",
                                    view: AnyView(ClipboardPane(model: ClipboardSettingsModel(feature: clipboard)))),
            SettingsPaneDescription(id: "permissions", title: "Permissions", symbol: "lock.shield",
                                    view: AnyView(PermissionsPane(model: PermissionsModel(clipboard: clipboard)))),
        ]
    }

    func updateStatusItem() {
        if Preferences.shared.showsMenuBarIcon {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "command", accessibilityDescription: "OruCommand")
            let menu = NSMenu()
            menu.addItem(withTitle: "Show OruCommand", action: #selector(showPanelFromMenu), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Settings…", action: #selector(showSettingsFromMenu), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit OruCommand", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            statusItem = item
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func showPanelFromMenu() { panel.show() }
    @objc private func showSettingsFromMenu() { showSettings() }

    /// The app never shows a menu bar of its own, but the Settings window still needs the
    /// standard key equivalents (⌘W, ⌘Q, copy and paste in text fields).
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "Quit OruCommand", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        for menu in [app, edit, window] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    /// When the kernel started this process.
    static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }()
}
