import AppKit
import OruCommandCore

/// A command of OruCommand itself: Settings, Quit, and what the features add (Clipboard History,
/// each window action).
struct Command {
    let id: String
    let title: String
    var aliases: [String] = []
    var symbol: String
    var kind = "Command"
    var actionTitle = "Run"
    var after: ItemAction.After = .close
    /// When this returns false the command is left out of the results (Pause while paused).
    var isAvailable: (() -> Bool)?
    let run: (ActionContext) -> Void
}

/// The root mode: apps, System Settings panes and commands in one ranked list.
final class LauncherMode: PanelMode {
    let id = "launcher"
    let keyword: String? = nil
    let title = "OruCommand"
    let symbol = "magnifyingglass"
    let placeholder = "Search apps and commands"
    let layout = PanelLayout.list

    private let index: AppIndex
    private let store: UsageStore?
    private(set) var history: UsageHistory
    private var commands: [Command] = []
    private var items: [ResultItem] = []
    private var candidates: [Candidate] = []
    private var positions: [String: Int] = [:]
    private var availability: [String: () -> Bool] = [:]
    private var needsRebuild = true
    private var suggestions: [ResultItem]?

    static let resultLimit = 40
    static let suggestionCount = 8

    init(index: AppIndex, store: UsageStore?) {
        self.index = index
        self.store = store
        history = store?.load() ?? UsageHistory()
        store?.remove(history.prune(now: Date().timeIntervalSince1970))
        index.onChange = { [weak self] in self?.invalidate() }
    }

    func add(_ new: [Command]) {
        commands.append(contentsOf: new)
        invalidate()
    }

    private func invalidate() {
        needsRebuild = true
        suggestions = nil
    }

    func emptyMessage(for query: String) -> String {
        query.isEmpty ? "" : "No results for “\(query)”"
    }

    // MARK: Building the searchable list

    private func rebuildIfNeeded() {
        guard needsRebuild else { return }
        needsRebuild = false
        items.removeAll(keepingCapacity: true)
        candidates.removeAll(keepingCapacity: true)
        availability.removeAll()

        for app in index.apps {
            let url = URL(fileURLWithPath: app.path)
            let item = ResultItem(
                id: "app:" + app.path, title: app.name, kind: "Application", icon: .file(app.path),
                primary: ItemAction(title: "Open") { _ in
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                },
                secondary: ItemAction(title: "Show in Finder") { _ in
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                })
            items.append(item)
            candidates.append(Candidate(id: item.id, title: app.name, aliases: app.fileName.map { [$0] } ?? [], bias: 2))
        }
        for pane in index.panes {
            let item = ResultItem(
                id: "pane:" + pane.id, title: pane.name, kind: "System Settings", icon: .file(pane.path),
                primary: ItemAction(title: "Open") { _ in NSWorkspace.shared.open(pane.url) },
                secondary: pane.url.isFileURL ? ItemAction(title: "Show in Finder") { _ in
                    NSWorkspace.shared.activateFileViewerSelecting([pane.url])
                } : nil)
            items.append(item)
            candidates.append(Candidate(id: item.id, title: pane.name))
        }
        for command in commands {
            let item = ResultItem(
                id: "command:" + command.id, title: command.title, kind: command.kind, icon: .symbol(command.symbol),
                primary: ItemAction(title: command.actionTitle, after: command.after, run: command.run))
            items.append(item)
            candidates.append(Candidate(id: item.id, title: command.title, aliases: command.aliases, bias: 1))
            if let isAvailable = command.isAvailable { availability[item.id] = isAvailable }
        }
        positions = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
    }

    // MARK: Results

    func results(for query: String) -> [ResultSection] {
        rebuildIfNeeded()
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return [ResultSection(title: nil, items: emptyState())] }
        let ranked = Ranker.rank(query: trimmed, candidates: candidates, history: history,
                                 now: Date().timeIntervalSince1970, limit: LauncherMode.resultLimit)
        let found = ranked.map { items[$0.index] }.filter { availability[$0.id]?() ?? true }
        return [ResultSection(title: nil, items: found)]
    }

    /// The most used apps and commands. Until OruCommand has enough history of its own, the apps
    /// kept in the Dock and the ones macOS has seen used most fill in, so the first panel isn't blank.
    private func emptyState() -> [ResultItem] {
        if let suggestions { return suggestions }
        var chosen: [ResultItem] = []
        var seen = Set<String>()
        func take(_ id: String) {
            guard chosen.count < LauncherMode.suggestionCount, let position = positions[id], seen.insert(id).inserted,
                  availability[id]?() ?? true else { return }
            chosen.append(items[position])
        }
        history.mostUsed(now: Date().timeIntervalSince1970).forEach(take)
        if chosen.count < LauncherMode.suggestionCount {
            AppIndex.dockApps().forEach { take("app:" + $0) }
            index.systemMostUsed.forEach { take("app:" + $0) }
        }
        suggestions = chosen
        IconCache.shared.warm(chosen.map(\.icon), size: Metrics.iconSize)
        return chosen
    }

    /// Loads the pictures the first panel will show, ahead of the first hot key press.
    func prepare() {
        rebuildIfNeeded()
        _ = emptyState()
    }

    func recordPick(query: String, item: ResultItem) {
        let changed = history.record(query: query, item: item.id, now: Date().timeIntervalSince1970)
        store?.save(changed)
        suggestions = nil
    }
}
