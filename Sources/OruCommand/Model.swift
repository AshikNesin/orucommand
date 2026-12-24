import AppKit
import OruCommandCore

/// Where a row's picture comes from. Loaded lazily by `IconCache`.
enum IconSource: Hashable {
    /// The Finder icon of a file or app.
    case file(String)
    /// An SF Symbol, drawn in the secondary label colour.
    case symbol(String)
    /// OruCommand's own icon.
    case appIcon
    /// An image file on disk, scaled to fit (clipboard thumbnails).
    case image(String)
    /// A character drawn as the picture (emoji).
    case text(String)
    /// The icon of the app with this bundle id (the source of a clipboard item).
    case bundle(String)
}

/// What the panel knows when an action runs.
struct ActionContext {
    /// The app that was in front when the panel opened. Paste and window actions act on it.
    let previousApp: NSRunningApplication?
    let panel: PanelController
}

struct ItemAction {
    enum After {
        /// Close the panel, then run. For anything that hands over to another app.
        case close
        /// Keep the panel open and reload the results (pin, delete).
        case refresh
        /// Keep the panel open as it is.
        case stay
    }

    let title: String
    var after: After = .close
    let run: (ActionContext) -> Void
}

/// One row in the list, or one cell in a grid.
struct ResultItem {
    let id: String
    var title: String
    var subtitle: String?
    /// The quiet label on the right of a row: "Application", "System Settings", "Command".
    var kind: String = ""
    var icon: IconSource
    /// `↩`
    var primary: ItemAction
    /// `⌘↩`
    var secondary: ItemAction?
    /// Further actions, by the id of the panel shortcut that runs them (pin, delete).
    var extras: [String: ItemAction] = [:]
    /// Whether picking this row teaches the ranking.
    var learns = true
    /// A small badge after the title (pinned, running).
    var badgeSymbol: String?
}

struct ResultSection {
    var title: String?
    var items: [ResultItem]
}

enum PanelLayout: Equatable {
    case list
    /// A grid of square cells showing only each item's picture.
    case grid(columns: Int)
}

/// One thing the panel can be showing. The launcher is the root mode; the others are entered by
/// typing their keyword then Tab or Space, by their command, or by their own global shortcut.
protocol PanelMode: AnyObject {
    var id: String { get }
    /// "clip", "emoji", "win". Nil for the launcher.
    var keyword: String? { get }
    /// Shown as the token in the search field while the mode is active.
    var title: String { get }
    var symbol: String { get }
    var placeholder: String { get }
    var layout: PanelLayout { get }
    /// False while the mode can't be used (window management in limited mode): its keyword and
    /// shortcut then do nothing.
    var isEnabled: Bool { get }
    /// Text for an empty result list.
    func emptyMessage(for query: String) -> String
    /// The quiet text at the left of the footer.
    func footerNote(for query: String, selected: ResultItem?) -> String
    func results(for query: String) -> [ResultSection]
    /// Called when the panel shows this mode and when it stops. Hook for loading and freeing.
    func activate(reload: @escaping () -> Void)
    func deactivate()
}

extension PanelMode {
    var isEnabled: Bool { true }
    func footerNote(for query: String, selected: ResultItem?) -> String { "" }
    func activate(reload: @escaping () -> Void) {}
    func deactivate() {}
}

/// Ids of the shortcuts the shell itself defines. Features add their own.
enum ShortcutID {
    static let toggle = "panel.toggle"
    static let run = "panel.run"
    static let secondAction = "panel.secondAction"
    static let pickRow = "panel.pickRow"
    static let moveUp = "panel.moveUp"
    static let moveDown = "panel.moveDown"
    static let close = "panel.close"
    static let settings = "panel.settings"
}
