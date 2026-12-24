import AppKit
import OruCommandCore

/// The floating panel. Built once at launch and kept hidden, so showing it is only a matter of
/// putting an existing window on screen.
final class PanelController: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: PanelWindow
    private let background = PanelBackgroundView()
    private let container = FlippedView()
    private let searchBar = SearchBarView()
    private let list = ResultListView()
    private let grid = ResultGridView()
    private let empty = EmptyView()
    private let footer = FooterView()
    private let lines = PanelLinesView()

    private let registry: ShortcutRegistry
    private let root: PanelMode
    private(set) var mode: PanelMode
    private var modes: [PanelMode] = []
    private var trim: DispatchWorkItem?
    private var presenter: ResultsPresenter
    private var contentHeight: CGFloat = 0
    private var topEdge: CGFloat = 0
    private var hintsShown = false

    /// The app that was in front when the panel opened.
    private(set) var previousApp: NSRunningApplication?
    /// Called when a row is run, with the query that found it. Feeds the ranking.
    var onPick: ((_ query: String, _ item: ResultItem, _ mode: PanelMode) -> Void)?
    var onOpenSettings: (() -> Void)?

    var isVisible: Bool { window.isVisible }
    var query: String { searchBar.field.stringValue }

    init(registry: ShortcutRegistry, root: PanelMode) {
        self.registry = registry
        self.root = root
        mode = root
        presenter = list
        window = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: 200),
                             styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                             backing: .buffered, defer: false)
        super.init()

        window.isFloatingPanel = true
        window.level = .modalPanel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.delegate = self
        window.contentView = background

        container.frame = background.content.bounds
        container.autoresizingMask = [.width, .height]
        background.content.addSubview(container)
        for view in [searchBar, list, grid, empty, footer] as [NSView] { container.addSubview(view) }
        grid.isHidden = true
        empty.isHidden = true
        lines.frame = background.bounds
        lines.autoresizingMask = [.width, .height]
        background.addSubview(lines)

        searchBar.field.delegate = self
        for presenter in [list, grid] as [ResultsPresenter] {
            presenter.onActivate = { [weak self] item, secondary in self?.activate(item, secondary: secondary) }
            presenter.onSelectionChange = { [weak self] in self?.updateFooter() }
        }
        window.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        window.modifiersHandler = { [weak self] flags in self?.modifiersChanged(flags) }
        registry.observe { [weak self] in self?.updateFooter() }

        apply(mode: root)
        reload()
        // Draw once while hidden so the first real show has nothing left to set up.
        window.displayIfNeeded()
    }

    /// Runs every mode through the panel once, invisibly, at launch. The first time anything is
    /// drawn AppKit sets up fonts, the text editor, symbol images and window surfaces, which takes
    /// tens of milliseconds; paying that here keeps the first hot key press and the first key
    /// stroke as quick as every later one.
    func prewarm() {
        guard !isVisible else { return }
        window.alphaValue = 0
        if let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: visible.midX - Metrics.width / 2, y: visible.midY))
        }
        window.orderFrontRegardless()
        window.makeFirstResponder(searchBar.field)
        for mode in modes + [root] {
            for query in ["a", ""] {
                searchBar.field.stringValue = query
                apply(mode: mode)
                reload()
                flush()
            }
        }
        window.orderOut(nil)
        window.alphaValue = 1
    }

    /// Adds a mode that can be entered by keyword.
    func register(_ mode: PanelMode) { modes.append(mode) }

    // MARK: Showing and hiding

    func toggle() { isVisible ? hide() : show() }

    /// For a mode's own global shortcut: opens straight in it, or closes if it is showing.
    func toggle(in mode: PanelMode) {
        guard mode.isEnabled else { return }
        if isVisible, self.mode === mode { hide() } else if isVisible { enter(mode) } else { show(in: mode) }
    }

    /// Shows the panel empty and ready to type, in the launcher or straight in a mode.
    func show(in mode: PanelMode? = nil) {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }

        searchBar.field.stringValue = ""
        apply(mode: mode ?? root)
        reload()

        let screen = NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            // The top edge is fixed and the panel grows downwards, so the search field never moves.
            // A full panel then sits with its middle slightly above the middle of the screen.
            topEdge = (visible.maxY - visible.height * 0.2).rounded()
            let x = (visible.midX - Metrics.width / 2).rounded()
            window.setFrame(NSRect(x: x, y: topEdge - contentHeight, width: Metrics.width, height: contentHeight), display: false)
        }
        setRowHints(false)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(searchBar.field)
    }

    func hide() {
        guard isVisible else { return }
        window.orderOut(nil)
        // Hand memory freed by this session (result rows, pictures) back to the system once
        // the panel has been away for a moment.
        trim?.cancel()
        let work = DispatchWorkItem {
            IconCache.shared.removeGlyphs()
            malloc_zone_pressure_relief(nil, 0)
        }
        trim = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        if mode !== root {
            mode.deactivate()
            mode = root
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking away closes the panel.
        hide()
    }

    // MARK: Modes

    func enter(_ mode: PanelMode) {
        searchBar.field.stringValue = ""
        apply(mode: mode)
        reload()
    }

    private func apply(mode new: PanelMode) {
        if new !== mode {
            mode.deactivate()
            mode = new
        }
        new.activate { [weak self, weak new] in
            guard let self, let new, self.mode === new, self.isVisible else { return }
            self.reload(keepingSelection: true)
        }
        searchBar.setPlaceholder(new.placeholder)
        searchBar.setMode(title: new === root ? nil : new.title, symbol: new.symbol)
        let wanted: ResultsPresenter
        if case .grid(let columns) = new.layout {
            grid.columns = columns
            wanted = grid
        } else {
            wanted = list
        }
        presenter = wanted
        list.isHidden = wanted !== list
        grid.isHidden = wanted !== grid
    }

    // MARK: Results

    func controlTextDidChange(_ notification: Notification) { reload() }

    func reload(keepingSelection: Bool = false) {
        let remembered = keepingSelection ? presenter.selectedItem?.id : nil
        presenter.show(mode.results(for: query))
        if let remembered { presenter.select(id: remembered) }
        let isEmpty = presenter.isEmpty
        let message = isEmpty ? mode.emptyMessage(for: query) : ""
        empty.message = message
        empty.isHidden = message.isEmpty
        presenter.isHidden = isEmpty
        updateFooter()
        resize()
        if hintsShown { setRowHints(true) }
    }

    private func resize() {
        let resultsHeight: CGFloat
        if !presenter.isEmpty { resultsHeight = presenter.preferredHeight }
        else if !empty.isHidden { resultsHeight = EmptyView.height }
        else { resultsHeight = 0 }

        let width = Metrics.width
        var y: CGFloat = 0
        searchBar.frame = NSRect(x: 0, y: y, width: width, height: Metrics.searchHeight)
        y += Metrics.searchHeight
        var separators: [CGFloat] = []
        if resultsHeight > 0 {
            separators.append(y)
            y += 1
            let frame = NSRect(x: 0, y: y, width: width, height: resultsHeight)
            list.frame = frame
            grid.frame = frame
            empty.frame = frame
            y += resultsHeight
        }
        separators.append(y)
        y += 1
        footer.frame = NSRect(x: 0, y: y, width: width, height: Metrics.footerHeight)
        y += Metrics.footerHeight
        lines.separators = separators
        lines.footerHeight = Metrics.footerHeight

        guard y != contentHeight else { return }
        contentHeight = y
        if isVisible {
            window.setFrame(NSRect(x: window.frame.minX, y: topEdge - y, width: width, height: y), display: true)
        } else {
            window.setContentSize(NSSize(width: width, height: y))
        }
    }

    private func updateFooter() {
        var hints: [FooterView.Hint] = []
        if let item = presenter.selectedItem {
            if let secondary = item.secondary, let combo = registry.combo(for: ShortcutID.secondAction) {
                hints.append(.init(title: secondary.title, keycaps: combo.keycaps))
            }
            hints.append(.init(title: item.primary.title, keycaps: registry.combo(for: ShortcutID.run)?.keycaps ?? ["↩"]))
        }
        footer.hints = hints
        footer.note = mode.footerNote(for: query, selected: presenter.selectedItem)
    }

    // MARK: Running actions

    private func activate(_ item: ResultItem, secondary: Bool) {
        if secondary, let action = item.secondary { run(action, on: item) }
        else if !secondary { run(item.primary, on: item) }
    }

    func run(_ action: ItemAction, on item: ResultItem) {
        let context = ActionContext(previousApp: previousApp, panel: self)
        if item.learns { onPick?(query, item, mode) }
        switch action.after {
        case .close:
            hide()
            action.run(context)
        case .refresh:
            action.run(context)
            reload(keepingSelection: true)
        case .stay:
            action.run(context)
        }
    }

    // MARK: Keyboard

    private func handleKey(_ event: NSEvent) -> Bool {
        // Leave keys alone while an input method is composing (Japanese, accents).
        if let editor = searchBar.field.currentEditor() as? NSTextView, editor.hasMarkedText() { return false }
        let combo = KeyCombo(event: event)

        if combo.modifiers.isEmpty || combo.modifiers == .shift {
            if case .grid = mode.layout, combo.modifiers.isEmpty {
                // In a grid the arrows move between cells unless there is text to move through.
                if combo.keyCode == Key.left, caretAtStart { presenter.move(.left); return true }
                if combo.keyCode == Key.right, caretAtEnd { presenter.move(.right); return true }
            }
            if combo.keyCode == Key.tab {
                enterModeForTypedKeyword()
                return true
            }
            if combo.keyCode == Key.space, combo.modifiers.isEmpty, enterModeForTypedKeyword() { return true }
            if combo.keyCode == Key.delete, query.isEmpty, mode !== root {
                enter(root)
                return true
            }
        }

        if let shortcut = registry.panelShortcut(for: combo) {
            switch shortcut.id {
            case ShortcutID.close: hide()
            case ShortcutID.moveUp: presenter.move(.up)
            case ShortcutID.moveDown: presenter.move(.down)
            case ShortcutID.run:
                if let item = presenter.selectedItem { run(item.primary, on: item) }
            case ShortcutID.secondAction:
                if let item = presenter.selectedItem, let action = item.secondary { run(action, on: item) }
            case ShortcutID.pickRow:
                if let row = shortcut.row, let item = presenter.visibleItem(row) { run(item.primary, on: item) }
            case ShortcutID.settings:
                hide()
                onOpenSettings?()
            default:
                // A feature's own shortcut: the selected row decides what it does (pin, delete).
                guard let item = presenter.selectedItem, let action = item.extras[shortcut.id] else { return false }
                run(action, on: item)
            }
            return true
        }

        // The panel has no menu bar, so the standard editing keys are passed on by hand.
        if combo.modifiers == .command, let characters = event.charactersIgnoringModifiers {
            let action: Selector?
            switch characters {
            case "a": action = #selector(NSText.selectAll(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "v": action = #selector(NSText.paste(_:))
            case "x": action = #selector(NSText.cut(_:))
            case "z": action = Selector(("undo:"))
            default: action = nil
            }
            if let action { return NSApp.sendAction(action, to: nil, from: self) }
        }
        return false
    }

    private var caretAtStart: Bool {
        guard let editor = searchBar.field.currentEditor() else { return true }
        return editor.selectedRange.location == 0 && editor.selectedRange.length == 0
    }

    private var caretAtEnd: Bool {
        guard let editor = searchBar.field.currentEditor() else { return true }
        return editor.selectedRange.location == (query as NSString).length
    }

    /// "clip" then Tab or Space switches to the clipboard, and so on.
    @discardableResult
    private func enterModeForTypedKeyword() -> Bool {
        guard mode === root else { return false }
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty, let match = modes.first(where: { $0.keyword == typed && $0.isEnabled }) else { return false }
        enter(match)
        return true
    }

    private func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        guard let combo = registry.combo(for: ShortcutID.pickRow) else { return }
        setRowHints(KeyModifiers(flags) == combo.modifiers && !combo.modifiers.isEmpty)
    }

    private func setRowHints(_ shown: Bool) {
        hintsShown = shown
        let prefix = registry.combo(for: ShortcutID.pickRow)?.modifiers.symbols
        presenter.setRowHints(shown ? prefix : nil)
    }

    #if DEBUG_TOOLS
    func debugState() -> [String: Any] {
        [
            "visible": isVisible, "key": window.isKeyWindow, "query": query, "mode": mode.id,
            "frame": NSStringFromRect(window.frame), "windowNumber": window.windowNumber,
            "items": presenter.allItems.map { ["id": $0.id, "title": $0.title, "subtitle": $0.subtitle ?? "", "kind": $0.kind] },
            "selected": presenter.selectedItem?.title ?? "", "selectedID": presenter.selectedItem?.id ?? "",
            "empty": empty.isHidden ? "" : empty.message,
            "footer": footer.hints.map { $0.title + " " + $0.keycaps.joined() }, "note": footer.note,
            "previousApp": previousApp?.localizedName ?? "",
        ]
    }
    #endif

    /// Finishes drawing now instead of at the end of the event loop pass. For measuring.
    func flush() {
        window.displayIfNeeded()
        CATransaction.flush()
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
