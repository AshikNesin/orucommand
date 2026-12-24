import AppKit
import OruCommandCore
import ServiceManagement
import SwiftUI

/// The Settings window: a standard toolbar-tabbed window whose panes are SwiftUI.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let tabs = NSTabViewController()
    private var identifiers: [String] = []
    private var sizeObservations: [NSKeyValueObservation] = []
    let shortcuts: ShortcutsModel

    init(app: AppDelegate) {
        shortcuts = ShortcutsModel(registry: app.registry, hotKeys: app.hotKeys)
        tabs.tabStyle = .toolbar
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        super.init(window: window)
        window.delegate = self

        add("general", "General", "gearshape", GeneralPane(model: GeneralModel(app: app)))
        add("shortcuts", "Shortcuts", "keyboard", ShortcutsPane(model: shortcuts))
        for pane in app.extraSettingsPanes() { add(pane.id, pane.title, pane.symbol, pane.view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func add<Content: View>(_ id: String, _ title: String, _ symbol: String, _ view: Content) {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = .preferredContentSize
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        tabs.addTabViewItem(item)
        identifiers.append(id)
        // A pane can grow or shrink while it is showing (a footnote changes); the tab controller
        // only sizes the window when the tab changes, so follow along here.
        sizeObservations.append(controller.observe(\.preferredContentSize) { [weak self] controller, _ in
            DispatchQueue.main.async { self?.fit(to: controller) }
        })
    }

    private func fit(to controller: NSViewController) {
        guard let window, window.isVisible, tabs.tabViewItems[tabs.selectedTabViewItemIndex].viewController === controller else { return }
        let wanted = window.frameRect(forContentRect: NSRect(origin: .zero, size: controller.preferredContentSize)).size
        guard wanted.height > 100, abs(wanted.height - window.frame.height) > 0.5 else { return }
        var frame = window.frame
        frame.origin.y += frame.height - wanted.height
        frame.size.height = wanted.height
        window.setFrame(frame, display: true, animate: false)
    }

    func show(tab: String?) {
        if let tab, let position = identifiers.firstIndex(of: tab) { tabs.selectedTabViewItemIndex = position }
        guard let window else { return }
        if !window.isVisible { window.center() }
        // An accessory app has to step forward by itself for its window to take the keyboard.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        shortcuts.stopRecording()
    }
}

struct SettingsPaneDescription {
    let id: String
    let title: String
    let symbol: String
    let view: AnyView
}

// MARK: - General

final class GeneralModel: ObservableObject {
    private weak var app: AppDelegate?
    @Published var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginNote: String?
    @Published var showsMenuBarIcon = Preferences.shared.showsMenuBarIcon
    @Published var limitedMode = Preferences.shared.limitedMode

    private var observer: NSObjectProtocol?

    init(app: AppDelegate) {
        self.app = app
        observer = NotificationCenter.default.addObserver(forName: Preferences.limitedModeChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.limitedMode != Preferences.shared.limitedMode else { return }
            self.limitedMode = Preferences.shared.limitedMode
        }
    }

    func setLaunchAtLogin(_ wanted: Bool) {
        do {
            if wanted { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginNote = nil
        } catch {
            loginNote = "Couldn't change this: \(error.localizedDescription)"
        }
        refresh()
    }

    func setShowsMenuBarIcon(_ wanted: Bool) {
        Preferences.shared.showsMenuBarIcon = wanted
        showsMenuBarIcon = wanted
        app?.updateStatusItem()
    }

    func setLimitedMode(_ wanted: Bool) {
        Preferences.shared.limitedMode = wanted
        limitedMode = wanted
    }

    func refresh() {
        let status = SMAppService.mainApp.status
        launchesAtLogin = status == .enabled
        if status == .requiresApproval {
            loginNote = "Allow OruCommand under System Settings → General → Login Items."
        }
    }

    func skinToneChanged() { app?.emoji.mode.skinToneChanged() }

    var toggleShortcut: String { app?.registry.combo(for: ShortcutID.toggle)?.display ?? "no shortcut" }
}

struct GeneralPane: View {
    @ObservedObject var model: GeneralModel

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: Binding(get: { model.launchesAtLogin }, set: model.setLaunchAtLogin))
                if let note = model.loginNote {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
                Toggle("Show icon in menu bar", isOn: Binding(get: { model.showsMenuBarIcon }, set: model.setShowsMenuBarIcon))
            } footer: {
                Text("OruCommand runs in the background with no Dock icon. Press \(model.toggleShortcut) to open it; type “settings” there to come back here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Picker("This Mac", selection: Binding(get: { model.limitedMode }, set: model.setLimitedMode)) {
                    Text("Full access").tag(false)
                    Text("Limited access").tag(true)
                }
            } footer: {
                Text(model.limitedMode
                     ? "For a Mac where you can't allow Accessibility, such as a managed work laptop. Return copies instead of pasting, and window management is hidden. Everything else works the same."
                     : "Choose Limited access on a Mac where you can't allow Accessibility, such as a managed work laptop.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                SkinTonePicker(changed: model.skinToneChanged)
            }
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: model.refresh)
    }
}

// MARK: - Shortcuts

final class ShortcutsModel: ObservableObject {
    let registry: ShortcutRegistry
    private let hotKeys: HotKeyCenter
    /// The shortcut whose recorder is listening, if any.
    @Published var recording: String? { didSet { hotKeys.isPaused = recording != nil } }
    @Published private(set) var revision = 0

    init(registry: ShortcutRegistry, hotKeys: HotKeyCenter) {
        self.registry = registry
        self.hotKeys = hotKeys
        registry.observe { [weak self] in self?.revision += 1 }
        observer = NotificationCenter.default.addObserver(forName: Preferences.limitedModeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.revision += 1
        }
    }

    private var observer: NSObjectProtocol?

    /// Shortcuts for things limited mode hides are hidden too.
    private func isShown(_ id: String) -> Bool { !(Preferences.shared.limitedMode && WindowFeature.owns(shortcut: id)) }

    struct Group: Identifiable {
        let id: String
        let definitions: [ShortcutDefinition]
    }

    var groups: [Group] {
        var order: [String] = []
        var byGroup: [String: [ShortcutDefinition]] = [:]
        for definition in registry.definitions where !definition.isFixed && isShown(definition.id) {
            if byGroup[definition.group] == nil { order.append(definition.group) }
            byGroup[definition.group, default: []].append(definition)
        }
        return order.map { Group(id: $0, definitions: byGroup[$0] ?? []) }
    }

    var fixed: [ShortcutDefinition] { registry.definitions.filter(\.isFixed) }

    func stopRecording() { recording = nil }

    /// What is wrong with a shortcut as it stands, to show under its row.
    func warning(for definition: ShortcutDefinition) -> String? {
        guard let combo = registry.combo(for: definition.id) else { return nil }
        if let others = registry.clashes()[definition.id]?.filter(isShown), !others.isEmpty {
            let names = others.compactMap { registry.definition($0)?.title }.map { "“\($0)”" }
            return "Also used by " + ListFormatter.localizedString(byJoining: names) + "."
        }
        if definition.scope == .global {
            if let use = ShortcutRegistry.systemUse(of: combo) {
                return "macOS uses \(combo.display) for \(use). Turn that off in System Settings → Keyboard → Keyboard Shortcuts first."
            }
            if hotKeys.failed.contains(definition.id) { return "Another app is already using this shortcut." }
        }
        return nil
    }

    func label(for definition: ShortcutDefinition) -> [String]? {
        guard let combo = registry.combo(for: definition.id) else { return nil }
        if definition.kind == .rowPicker { return [combo.modifiers.symbols + "1", "–", combo.modifiers.symbols + "9"] }
        return combo.keycaps
    }

    /// Takes what the recorder heard. Returns a message when the keys can't be used.
    func record(_ combo: KeyCombo, for definition: ShortcutDefinition) -> String? {
        var combo = combo
        if definition.kind == .rowPicker { combo.keyCode = Key.digits[0] }
        if let problem = registry.problem(with: combo, for: definition.id) { return problem.message }
        recording = nil
        registry.set(combo, for: definition.id)
        return nil
    }

    func clear(_ definition: ShortcutDefinition) {
        recording = nil
        registry.set(nil, for: definition.id)
    }
}

struct ShortcutsPane: View {
    @ObservedObject var model: ShortcutsModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                ForEach(model.groups) { group in
                    Section(group.id) {
                        ForEach(group.definitions, id: \.id) { definition in
                            ShortcutRow(model: model, definition: definition)
                        }
                    }
                }
                Section {
                    LabeledContent("Always the same") {
                        Text(model.fixed.map { "\($0.defaultCombo?.display ?? "") \($0.title.lowercased())" }.joined(separator: "  ·  "))
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text("Click a shortcut, then press the new keys. ⌫ removes it, Esc cancels.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset to Defaults") { model.stopRecording(); model.registry.resetAll() }
                    .disabled(!model.registry.hasChanges)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: min(560, CGFloat(250 + model.registry.definitions.count * 34)))
    }
}

struct ShortcutRow: View {
    @ObservedObject var model: ShortcutsModel
    let definition: ShortcutDefinition
    @State private var problem: String?

    var body: some View {
        let warning = problem ?? model.warning(for: definition)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(definition.title)
                Spacer()
                if model.registry.isChanged(definition.id) {
                    Button {
                        problem = nil
                        model.stopRecording()
                        model.registry.reset(definition.id)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .help("Reset to \(definition.defaultCombo?.display ?? "none")")
                }
                ShortcutRecorder(
                    keycaps: model.label(for: definition),
                    isRecording: model.recording == definition.id,
                    begin: { problem = nil; model.recording = definition.id },
                    cancel: { problem = nil; if model.recording == definition.id { model.recording = nil } },
                    clear: { problem = nil; model.clear(definition) },
                    record: { problem = model.record($0, for: definition) })
                    .frame(width: 150, height: 24)
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A control that shows a shortcut and, when clicked, listens for a new one.
struct ShortcutRecorder: NSViewRepresentable {
    let keycaps: [String]?
    let isRecording: Bool
    let begin: () -> Void
    let cancel: () -> Void
    let clear: () -> Void
    let record: (KeyCombo) -> Void

    func makeNSView(context: Context) -> RecorderControl { RecorderControl() }

    func updateNSView(_ control: RecorderControl, context: Context) {
        control.keycaps = keycaps
        control.begin = begin
        control.cancel = cancel
        control.clear = clear
        control.record = record
        control.isRecording = isRecording
    }
}

final class RecorderControl: NSView {
    var keycaps: [String]? { didSet { needsDisplay = true } }
    var begin: (() -> Void)?
    var cancel: (() -> Void)?
    var clear: (() -> Void)?
    var record: ((KeyCombo) -> Void)?
    private var monitor: Any?
    private var heldModifiers: KeyModifiers = []

    var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            needsDisplay = true
            isRecording ? startListening() : stopListening()
        }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityLabel() -> String? {
        isRecording ? "Recording shortcut" : (keycaps?.joined() ?? "No shortcut")
    }

    override func accessibilityPerformPress() -> Bool {
        isRecording ? cancel?() : begin?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if isRecording { cancel?() } else { window?.makeFirstResponder(self); begin?() }
    }

    override func resignFirstResponder() -> Bool {
        if isRecording { cancel?() }
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopListening() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func startListening() {
        heldModifiers = []
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isRecording, event.window === self.window else { return event }
            if event.type == .flagsChanged {
                self.heldModifiers = KeyModifiers(event.modifierFlags)
                self.needsDisplay = true
                return event
            }
            let combo = KeyCombo(event: event)
            if combo.modifiers.isEmpty, combo.keyCode == Key.escape { self.cancel?() }
            else if combo.modifiers.isEmpty, combo.keyCode == Key.delete || combo.keyCode == Key.forwardDelete { self.clear?() }
            else { self.record?(combo) }
            return nil
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        heldModifiers = []
    }

    /// Records a combination as if it had been typed. For tests.
    func simulate(_ combo: KeyCombo) { record?(combo) }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.quaternaryLabelColor.withAlphaComponent(0.08)).setFill()
        path.fill()
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = isRecording ? 1.5 : 1
        path.stroke()

        let text: String
        let color: NSColor
        if isRecording {
            text = heldModifiers.isEmpty ? "Type shortcut…" : heldModifiers.symbols
            color = heldModifiers.isEmpty ? .secondaryLabelColor : .labelColor
        } else if let keycaps {
            text = keycaps.joined(separator: " ")
            color = .labelColor
        } else {
            text = "Record Shortcut"
            color = .tertiaryLabelColor
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                                withAttributes: attributes)
    }
}
