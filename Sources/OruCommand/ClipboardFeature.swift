import AppKit
import ClipboardKit
import OruCommandCore

extension ShortcutID {
    static let clipboardOpen = "clipboard.open"
    static let clipboardPin = "clipboard.pin"
    static let clipboardDelete = "clipboard.delete"
}

extension Preferences {
    var clipboardMaxItems: Int {
        get { defaults.object(forKey: "clipboardMaxItems") as? Int ?? 500 }
        set { defaults.set(newValue, forKey: "clipboardMaxItems") }
    }

    /// 0 keeps items until the count limit pushes them out.
    var clipboardMaxAgeDays: Int {
        get { defaults.object(forKey: "clipboardMaxAgeDays") as? Int ?? 30 }
        set { defaults.set(newValue, forKey: "clipboardMaxAgeDays") }
    }

    var clipboardExcludedApps: [String] {
        get { defaults.stringArray(forKey: "clipboardExcludedApps") ?? ClipboardSettings.suggestedExcludedBundleIDs.sorted() }
        set { defaults.set(newValue, forKey: "clipboardExcludedApps") }
    }

    var clipboardPaused: Bool {
        get { defaults.bool(forKey: "clipboardPaused") }
        set { defaults.set(newValue, forKey: "clipboardPaused") }
    }

    var clipboardSettings: ClipboardSettings {
        ClipboardSettings(maxItems: clipboardMaxItems,
                          maxAge: clipboardMaxAgeDays > 0 ? TimeInterval(clipboardMaxAgeDays) * 86400 : nil,
                          excludedBundleIDs: Set(clipboardExcludedApps))
    }
}

/// Clipboard history (PRD 6.2): the `clip` mode, its commands and shortcuts, on top of ClipboardKit.
final class ClipboardFeature {
    let history: ClipboardHistory?
    let mode: ClipboardMode
    private weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        history = try? ClipboardHistory(directory: app.dataDirectory.appendingPathComponent("Clipboard", isDirectory: true),
                                        settings: Preferences.shared.clipboardSettings,
                                        pasteboard: SystemPasteboard(Paster.pasteboard))
        mode = ClipboardMode(history: history, registry: app.registry)
        mode.openPermissions = { [weak app] in app?.showSettings(tab: "permissions") }
        if Preferences.shared.clipboardPaused { history?.pause() }
        history?.startMonitoring()
    }

    static let shortcuts: [ShortcutDefinition] = [
        .init(id: ShortcutID.clipboardOpen, title: "Open Clipboard History", group: "General", scope: .global, defaultCombo: nil),
        .init(id: ShortcutID.clipboardPin, title: "Pin or unpin", group: "Clipboard history", scope: .panel,
              defaultCombo: KeyCombo(Key.p, .command)),
        .init(id: ShortcutID.clipboardDelete, title: "Delete", group: "Clipboard history", scope: .panel,
              defaultCombo: KeyCombo(Key.delete, .command)),
    ]

    var isPaused: Bool { history?.isPaused ?? false }

    func setPaused(_ paused: Bool) {
        Preferences.shared.clipboardPaused = paused
        paused ? history?.pause() : history?.resume()
    }

    func applySettings() {
        history?.settings = Preferences.shared.clipboardSettings
    }

    /// Asks first: this can't be undone.
    func clearWithConfirmation() {
        let alert = NSAlert()
        alert.messageText = "Clear clipboard history?"
        alert.informativeText = "Every item is deleted from this Mac, pinned ones included. This can't be undone."
        alert.addButton(withTitle: "Clear History").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { clear() }
    }

    func clear() {
        do { try history?.clearAll() } catch { Toast.shared.show(error.localizedDescription) }
    }

    func commands() -> [Command] {
        [
            Command(id: "clipboard", title: "Clipboard History", aliases: ["clip", "Paste", "Copied"], symbol: "doc.on.clipboard",
                    actionTitle: "Open", after: .stay) { [weak self] context in
                guard let self else { return }
                context.panel.enter(self.mode)
            },
            Command(id: "clipboard.clear", title: "Clear Clipboard History", aliases: ["Delete clipboard", "Wipe clipboard"],
                    symbol: "trash", actionTitle: "Clear…") { [weak self] _ in self?.clearWithConfirmation() },
            Command(id: "clipboard.pause", title: "Pause Clipboard History", aliases: ["Stop recording clipboard"],
                    symbol: "pause.circle", actionTitle: "Pause",
                    isAvailable: { [weak self] in self?.isPaused == false }) { [weak self] _ in
                self?.setPaused(true)
                Toast.shared.show("Clipboard history is paused.", symbol: "pause.circle")
            },
            Command(id: "clipboard.resume", title: "Resume Clipboard History", aliases: ["Start recording clipboard"],
                    symbol: "play.circle", actionTitle: "Resume",
                    isAvailable: { [weak self] in self?.isPaused == true }) { [weak self] _ in
                self?.setPaused(false)
                Toast.shared.show("Clipboard history is recording again.", symbol: "play.circle")
            },
        ]
    }
}

final class ClipboardMode: PanelMode {
    let id = "clipboard"
    let keyword: String? = "clip"
    let title = "Clipboard"
    let symbol = "doc.on.clipboard"
    let placeholder = "Search clipboard history"
    let layout = PanelLayout.list

    private let history: ClipboardHistory?
    private let registry: ShortcutRegistry
    private var observer: NSObjectProtocol?
    var openPermissions: (() -> Void)?

    init(history: ClipboardHistory?, registry: ShortcutRegistry) {
        self.history = history
        self.registry = registry
    }

    func activate(reload: @escaping () -> Void) {
        guard observer == nil, let history else { return }
        // New copies appear while the panel is open.
        observer = NotificationCenter.default.addObserver(forName: ClipboardHistory.didChangeNotification,
                                                          object: history, queue: .main) { _ in reload() }
    }

    func deactivate() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    func emptyMessage(for query: String) -> String {
        guard let history else { return "Clipboard history couldn't open its storage." }
        if !query.isEmpty { return "No clipboard items match “\(query)”" }
        if history.isPaused { return "Clipboard history is paused. Run “Resume Clipboard History” to record again." }
        if history.pasteboardAccess == .alwaysDeny {
            return "macOS is blocking clipboard access. Allow OruCommand under Privacy & Security › Paste from Other Apps."
        }
        return "Nothing copied yet. Copy something and it shows up here."
    }

    func footerNote(for query: String, selected: ResultItem?) -> String {
        guard selected != nil else { return "" }
        var parts: [String] = []
        if let pin = registry.combo(for: ShortcutID.clipboardPin) { parts.append("\(pin.display) Pin") }
        if let delete = registry.combo(for: ShortcutID.clipboardDelete) { parts.append("\(delete.display) Delete") }
        return parts.joined(separator: "   ")
    }

    func results(for query: String) -> [ResultSection] {
        guard let history,
              let rows = try? history.search(ClipboardQuery(text: query, pinnedFirst: true, limit: 200)) else { return [] }
        let now = Date()
        var pinned: [ResultItem] = []
        var recent: [ResultItem] = []
        for row in rows {
            let item = self.item(for: row, now: now)
            if row.isPinned { pinned.append(item) } else { recent.append(item) }
        }
        if pinned.isEmpty { return [ResultSection(title: nil, items: recent)] }
        return [ResultSection(title: "Pinned", items: pinned), ResultSection(title: "History", items: recent)]
    }

    private func item(for row: ClipboardRow, now: Date) -> ResultItem {
        let id = row.id
        let icon: IconSource
        switch row.kind {
        case .image: icon = row.thumbnailURL.map { .image($0.path) } ?? .symbol("photo")
        case .link: icon = .symbol("link")
        case .file: icon = .symbol("doc")
        case .text: icon = .symbol("text.alignleft")
        }
        let age = shortAge(since: row.copiedAt, now: now)
        let source = row.sourceApp.name.map { "\($0) · \(age)" } ?? age

        var extras: [String: ItemAction] = [:]
        extras[ShortcutID.clipboardPin] = ItemAction(title: row.isPinned ? "Unpin" : "Pin", after: .refresh) { [weak self] _ in
            try? self?.history?.setPinned(id, !row.isPinned)
        }
        extras[ShortcutID.clipboardDelete] = ItemAction(title: "Delete", after: .refresh) { [weak self] _ in
            try? self?.history?.delete(id)
        }
        // In limited mode nothing can be pasted for the user, so Return copies and that is all.
        let limited = Preferences.shared.limitedMode
        let copy = ItemAction(title: "Copy") { [weak self] _ in self?.copy(id, thenPaste: false) }
        return ResultItem(
            id: "clip:\(id)", title: row.preview, kind: source, icon: icon,
            primary: limited ? copy : ItemAction(title: "Paste") { [weak self] _ in self?.copy(id, thenPaste: true) },
            secondary: limited ? nil : copy,
            extras: extras, learns: false, badgeSymbol: row.isPinned ? "pin.fill" : nil)
    }

    private func copy(_ id: ClipboardItemID, thenPaste: Bool) {
        do {
            try history?.copyToPasteboard(id)
        } catch {
            Toast.shared.show(error.localizedDescription)
            return
        }
        // Without the permission the item is still on the clipboard, and we say what is missing.
        if thenPaste, !Paster.pasteIntoFrontApp() {
            Toast.shared.show(Paster.missingPermissionMessage, action: openPermissions)
        }
    }
}
