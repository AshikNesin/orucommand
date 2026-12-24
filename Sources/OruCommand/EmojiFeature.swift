import AppKit
import EmojiKit
import OruCommandCore

extension ShortcutID {
    static let emojiOpen = "emoji.open"
}

extension Preferences {
    var emojiSkinTone: SkinTone {
        get { SkinTone(rawValue: defaults.integer(forKey: "emojiSkinTone")) ?? .none }
        set { defaults.set(newValue.rawValue, forKey: "emojiSkinTone") }
    }
}

/// Emoji search (PRD 6.3): the `emoji` mode, a grid, on top of EmojiKit.
final class EmojiFeature {
    let mode: EmojiMode

    init(app: AppDelegate) {
        mode = EmojiMode(directory: app.dataDirectory)
        mode.openPermissions = { [weak app] in app?.showSettings(tab: "permissions") }
    }

    static let shortcuts: [ShortcutDefinition] = [
        .init(id: ShortcutID.emojiOpen, title: "Open Emoji", group: "General", scope: .global, defaultCombo: nil),
    ]

    func commands() -> [Command] {
        [
            Command(id: "emoji", title: "Emoji", aliases: ["Emoji Picker", "Smiley", "Symbols"], symbol: "face.smiling",
                    actionTitle: "Open", after: .stay) { [weak self] context in
                guard let self else { return }
                context.panel.enter(self.mode)
            },
        ]
    }
}

final class EmojiMode: PanelMode {
    let id = "emoji"
    let keyword: String? = "emoji"
    let title = "Emoji"
    let symbol = "face.smiling"
    let placeholder = "Search emoji"
    let layout = PanelLayout.grid(columns: 12)

    private let directory: URL
    private var index: EmojiIndex?
    private var recents: EmojiRecents?
    private var groups: [ResultSection]?
    private var groupsTone = SkinTone.none
    var openPermissions: (() -> Void)?

    static let searchLimit = 96
    static let recentCount = 24

    init(directory: URL) {
        self.directory = directory
    }

    /// Reads the emoji data (about 3 ms). Called in the background after launch so the first
    /// open is instant, and again here in case the mode is opened before that finished.
    func load() {
        guard index == nil else { return }
        watchLimitedMode()
        let url = Bundle.main.url(forResource: "emoji", withExtension: "tsv") ?? EmojiIndex.bundledDataURL
        guard let url else { return }
        index = try? EmojiIndex(contentsOf: url, availability: .systemCached(in: directory))
        recents = EmojiRecents(directory: directory)
    }

    func activate(reload: @escaping () -> Void) { load() }

    func skinToneChanged() { groups = nil }

    private var observer: NSObjectProtocol?

    /// The rows are cached with their actions, which differ in limited mode.
    private func watchLimitedMode() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: Preferences.limitedModeChanged, object: nil, queue: .main) { [weak self] _ in
            self?.groups = nil
        }
    }

    func emptyMessage(for query: String) -> String {
        index == nil ? "The emoji data is missing from this build." : "No emoji match “\(query)”"
    }

    func footerNote(for query: String, selected: ResultItem?) -> String {
        guard let name = selected?.title, let first = name.first else { return "" }
        return first.uppercased() + name.dropFirst()
    }

    func results(for query: String) -> [ResultSection] {
        guard let index else { return [] }
        let tone = Preferences.shared.emojiSkinTone
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            return [ResultSection(title: nil, items: index.search(trimmed, skinTone: tone, limit: EmojiMode.searchLimit).map(item))]
        }
        if groups == nil || groupsTone != tone {
            groups = index.sections(skinTone: tone).map { ResultSection(title: $0.group.name, items: $0.matches.map(item)) }
            groupsTone = tone
        }
        var sections: [ResultSection] = []
        if let recents {
            let recent = index.recentEmoji(from: recents, skinTone: tone, limit: EmojiMode.recentCount)
            if !recent.isEmpty {
                // A different id from the same emoji further down, so selection can tell them apart.
                sections.append(ResultSection(title: "Recently Used", items: recent.map { item($0, prefix: "recent:") }))
            }
        }
        return sections + (groups ?? [])
    }

    private func item(_ match: EmojiMatch) -> ResultItem { item(match, prefix: "emoji:") }

    private func item(_ match: EmojiMatch, prefix: String) -> ResultItem {
        let limited = Preferences.shared.limitedMode
        let copy = ItemAction(title: "Copy") { [weak self] _ in self?.use(match, thenPaste: false) }
        return ResultItem(
            id: prefix + String(match.emoji.id), title: match.emoji.name, icon: .text(match.string),
            primary: limited ? copy : ItemAction(title: "Paste") { [weak self] _ in self?.use(match, thenPaste: true) },
            secondary: limited ? nil : copy,
            learns: false)
    }

    private func use(_ match: EmojiMatch, thenPaste: Bool) {
        recents?.record(match)
        Paster.copy(match.string)
        if thenPaste, !Paster.pasteIntoFrontApp() {
            Toast.shared.show(Paster.missingPermissionMessage, action: openPermissions)
        }
    }
}
