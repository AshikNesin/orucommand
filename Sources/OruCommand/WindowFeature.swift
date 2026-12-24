import AppKit
import OruCommandCore
import WindowKit

extension ShortcutID {
    static let windowOpen = "window.open"
    static func window(_ action: WindowAction) -> String { "window." + action.id }
}

/// Window management (PRD 6.4): every action is a command, has its own optional global
/// shortcut, and is listed in the `win` mode. WindowKit does the moving.
final class WindowFeature {
    let mode: WindowMode
    private let manager = MainActor.assumeIsolated { WindowManager() }
    private weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        mode = WindowMode(registry: app.registry)
        mode.perform = { [weak self] action, context in self?.perform(action, pid: context.previousApp?.processIdentifier) }
    }

    /// Only the shortcuts the PRD names are on from the start: Hyper + arrows and Hyper + ↩.
    /// Hyper + a letter is what OruKey users give to their own apps, so the other actions wait
    /// for the user to choose keys in Settings.
    private static let enabledByDefault: Set<WindowAction> = [.leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize]

    static let shortcuts: [ShortcutDefinition] =
        [.init(id: ShortcutID.windowOpen, title: "Open Window Management", group: "General", scope: .global, defaultCombo: nil)]
        + WindowAction.catalogue.map { item in
            let suggested = item.defaultShortcut
            let combo = KeyCombo(suggested.keyCode, KeyModifiers(rawValue: suggested.modifiers.rawValue))
            return ShortcutDefinition(id: ShortcutID.window(item.action), title: item.displayName, group: "Window management",
                                      scope: .global, defaultCombo: enabledByDefault.contains(item.action) ? combo : nil)
        }

    static func owns(shortcut id: String) -> Bool { id.hasPrefix("window.") }

    func registerHotKeys(_ hotKeys: HotKeyCenter) {
        for item in WindowAction.catalogue {
            // From a hot key there is no panel, so the window is whichever has the keyboard.
            hotKeys.on(ShortcutID.window(item.action)) { [weak self] in self?.perform(item.action, pid: nil) }
        }
    }

    func perform(_ action: WindowAction, pid: pid_t?) {
        MainActor.assumeIsolated {
            do {
                _ = try manager.perform(action, pid: pid)
            } catch WindowError.notTrusted {
                Toast.shared.show("Moving windows needs Accessibility permission. Click to set it up.") { [weak app] in
                    app?.showSettings(tab: "permissions")
                }
            } catch {
                Toast.shared.show(error.localizedDescription)
            }
        }
    }

    func commands() -> [Command] {
        var commands = [
            Command(id: "window", title: "Window Management", aliases: ["win", "Arrange windows", "Tile"], symbol: "macwindow",
                    actionTitle: "Open", after: .stay, isAvailable: { !Preferences.shared.limitedMode }) { [weak self] context in
                guard let self else { return }
                context.panel.enter(self.mode)
            },
        ]
        for item in WindowAction.catalogue {
            let action = item.action
            commands.append(Command(
                id: "window." + item.id, title: item.displayName,
                aliases: ["Window " + item.displayName] + item.keywords.filter { $0 != "window" },
                symbol: WindowMode.symbol(for: action), kind: "Window", actionTitle: "Apply",
                isAvailable: { !Preferences.shared.limitedMode }) { [weak self] context in
                self?.perform(action, pid: context.previousApp?.processIdentifier)
            })
        }
        return commands
    }
}

final class WindowMode: PanelMode {
    let id = "window"
    let keyword: String? = "win"
    let title = "Windows"
    let symbol = "macwindow"
    let placeholder = "Arrange the front window"
    let layout = PanelLayout.list
    var isEnabled: Bool { !Preferences.shared.limitedMode }

    private let registry: ShortcutRegistry
    private let candidates: [Candidate]
    var perform: ((WindowAction, ActionContext) -> Void)?

    init(registry: ShortcutRegistry) {
        self.registry = registry
        candidates = WindowAction.catalogue.map { Candidate(id: $0.id, title: $0.displayName, aliases: $0.keywords) }
    }

    func emptyMessage(for query: String) -> String { "No window actions match “\(query)”" }

    func footerNote(for query: String, selected: ResultItem?) -> String {
        Accessibility.isGranted ? "Acts on the window that was in front" : "Needs Accessibility permission"
    }

    func results(for query: String) -> [ResultSection] {
        let all = WindowAction.catalogue
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let chosen: [WindowActionDescriptor]
        if trimmed.isEmpty {
            chosen = all
        } else {
            chosen = Ranker.rank(query: trimmed, candidates: candidates, history: UsageHistory(), now: 0, limit: all.count)
                .map { all[$0.index] }
        }
        return [ResultSection(title: nil, items: chosen.map(item))]
    }

    private func item(_ descriptor: WindowActionDescriptor) -> ResultItem {
        let action = descriptor.action
        return ResultItem(
            id: "window:" + descriptor.id, title: descriptor.displayName,
            kind: registry.combo(for: ShortcutID.window(action))?.display ?? "",
            icon: .symbol(WindowMode.symbol(for: action)),
            primary: ItemAction(title: "Apply") { [weak self] context in self?.perform?(action, context) },
            learns: false)
    }

    static func symbol(for action: WindowAction) -> String {
        switch action {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeftQuarter: return "rectangle.inset.topleft.filled"
        case .topRightQuarter: return "rectangle.inset.topright.filled"
        case .bottomLeftQuarter: return "rectangle.inset.bottomleft.filled"
        case .bottomRightQuarter: return "rectangle.inset.bottomright.filled"
        case .firstThird: return "rectangle.leadingthird.inset.filled"
        case .centerThird: return "rectangle.center.inset.filled"
        case .lastThird: return "rectangle.trailingthird.inset.filled"
        case .firstTwoThirds: return "rectangle.leadinghalf.inset.filled"
        case .lastTwoThirds: return "rectangle.trailinghalf.inset.filled"
        case .maximize: return "rectangle.inset.filled"
        case .center: return "rectangle.center.inset.filled"
        case .restore: return "arrow.uturn.backward"
        case .nextDisplay: return "rectangle.righthalf.inset.filled.arrow.right"
        case .previousDisplay: return "rectangle.lefthalf.inset.filled.arrow.left"
        }
    }
}
