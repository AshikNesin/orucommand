import AppKit

/// The result list: an AppKit table with reused row views, one line per result.
final class ResultListView: NSView, ResultsPresenter, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case header(String)
        case item(Int)
    }

    private let scroll = NSScrollView()
    private let table = ListTableView()
    private var rows: [Row] = []
    private var items: [ResultItem] = []
    private var rowOfItem: [Int] = []
    private var selected: Int?
    private var hintPrefix: String?

    var onActivate: ((ResultItem, Bool) -> Void)?
    var onSelectionChange: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)

        scroll.documentView = table
        scroll.drawsBackground = false
        // No scroll bar: the selection shows where you are, and a bar that is always on (as with
        // a mouse attached) would cut into the rows.
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: Metrics.listPadding, left: 0, bottom: Metrics.listPadding, right: 0)
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = bounds
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: ResultsPresenter

    func show(_ sections: [ResultSection]) {
        rows.removeAll(keepingCapacity: true)
        items.removeAll(keepingCapacity: true)
        rowOfItem.removeAll(keepingCapacity: true)
        for section in sections where !section.items.isEmpty {
            if let title = section.title { rows.append(.header(title)) }
            for item in section.items {
                rowOfItem.append(rows.count)
                rows.append(.item(items.count))
                items.append(item)
            }
        }
        selected = items.isEmpty ? nil : 0
        table.reloadData()
        applySelection(scroll: false)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -Metrics.listPadding))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    var selectedItem: ResultItem? { selected.map { items[$0] } }
    var allItems: [ResultItem] { items }
    var isEmpty: Bool { items.isEmpty }

    var preferredHeight: CGFloat {
        var height = Metrics.listPadding * 2
        for row in rows {
            if case .header = row { height += Metrics.headerHeight } else { height += Metrics.rowHeight }
            if height >= Metrics.maxListHeight { return Metrics.maxListHeight }
        }
        return height
    }

    func move(_ direction: MoveDirection) {
        guard let current = selected, !items.isEmpty else { return }
        switch direction {
        case .down: selected = current + 1 < items.count ? current + 1 : 0
        case .up: selected = current > 0 ? current - 1 : items.count - 1
        case .left, .right: return
        }
        applySelection(scroll: true)
        onSelectionChange?()
    }

    func select(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        selected = index
        applySelection(scroll: true)
    }

    func visibleItem(_ number: Int) -> ResultItem? {
        let visible = visibleItemIndexes()
        return number < visible.count ? items[visible[number]] : nil
    }

    func setRowHints(_ prefix: String?) {
        guard prefix != hintPrefix else { return }
        hintPrefix = prefix
        refreshHints()
    }

    // MARK: Selection and hints

    private func applySelection(scroll shouldScroll: Bool) {
        guard let selected else { return table.deselectAll(nil) }
        let row = rowOfItem[selected]
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        guard shouldScroll else { return }
        // Bring a section header along when moving up to the first row under it.
        if row > 0, case .header = rows[row - 1] { table.scrollRowToVisible(row - 1) }
        table.scrollRowToVisible(row)
        if hintPrefix != nil { refreshHints() }
    }

    /// Item indexes of the rows that are fully in view, top to bottom.
    private func visibleItemIndexes() -> [Int] {
        let visibleRect = table.visibleRect
        let range = table.rows(in: visibleRect)
        guard range.length > 0 else { return [] }
        var indexes: [Int] = []
        for row in range.location..<(range.location + range.length) {
            guard case .item(let index) = rows[row] else { continue }
            let rect = table.rect(ofRow: row)
            if rect.minY >= visibleRect.minY - 1, rect.maxY <= visibleRect.maxY + 1 { indexes.append(index) }
        }
        return indexes
    }

    private func refreshHints() {
        let visible = visibleItemIndexes()
        table.enumerateAvailableRowViews { rowView, row in
            guard case .item(let index) = self.rows[row],
                  let cell = rowView.view(atColumn: 0) as? ResultCellView else { return }
            if let prefix = self.hintPrefix, let position = visible.firstIndex(of: index), position < 9 {
                cell.hint = prefix + String(position + 1)
            } else {
                cell.hint = nil
            }
        }
    }

    @objc private func clicked() {
        let row = table.clickedRow
        guard row >= 0, case .item(let index) = rows[row] else { return }
        selected = index
        applySelection(scroll: false)
        onSelectionChange?()
        let secondary = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        onActivate?(items[index], secondary)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return Metrics.headerHeight }
        return Metrics.rowHeight
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .item = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("row")
        return tableView.makeView(withIdentifier: identifier, owner: nil) as? ResultRowView ?? {
            let view = ResultRowView()
            view.identifier = identifier
            return view
        }()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let identifier = NSUserInterfaceItemIdentifier("header")
            let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? SectionHeaderView ?? {
                let view = SectionHeaderView()
                view.identifier = identifier
                return view
            }()
            view.title = title
            return view
        case .item(let index):
            let identifier = NSUserInterfaceItemIdentifier("cell")
            let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? ResultCellView ?? {
                let view = ResultCellView()
                view.identifier = identifier
                return view
            }()
            view.configure(items[index])
            view.hint = nil
            return view
        }
    }
}

/// A table that never takes keyboard focus: typing always goes to the search field.
private final class ListTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

/// Draws the selection as a rounded, inset highlight instead of a full-width bar.
final class ResultRowView: NSTableRowView {
    override var isSelected: Bool { didSet { if isSelected != oldValue { needsDisplay = true } } }
    override var isOpaque: Bool { false }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        Palette.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: Metrics.selectionInset, dy: 0), xRadius: 8, yRadius: 8).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

final class SectionHeaderView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override func layout() {
        super.layout()
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: Metrics.contentInset, y: (bounds.height - height) / 2 - 1,
                             width: bounds.width - Metrics.contentInset * 2, height: height)
    }
}

/// One result: picture, title, an optional quieter subtitle, and the kind on the right.
final class ResultCellView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let kindLabel = NSTextField(labelWithString: "")
    private let badgeView = NSImageView()
    private var source: IconSource?
    private var kind = ""

    /// A row shortcut such as "⌘1", shown in place of the kind while the modifier is held.
    var hint: String? {
        didSet {
            guard hint != oldValue else { return }
            kindLabel.stringValue = hint ?? kind
            kindLabel.textColor = hint == nil ? .tertiaryLabelColor : .secondaryLabelColor
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        iconView.imageScaling = .scaleProportionallyDown
        titleLabel.font = .systemFont(ofSize: 14)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .systemFont(ofSize: 13)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        kindLabel.font = .systemFont(ofSize: 12)
        kindLabel.textColor = .tertiaryLabelColor
        kindLabel.alignment = .right
        badgeView.contentTintColor = .tertiaryLabelColor
        badgeView.imageScaling = .scaleNone
        for view in [iconView, titleLabel, subtitleLabel, kindLabel, badgeView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func configure(_ item: ResultItem) {
        titleLabel.stringValue = item.title
        subtitleLabel.stringValue = item.subtitle ?? ""
        subtitleLabel.isHidden = item.subtitle == nil
        kind = item.kind
        kindLabel.stringValue = hint ?? kind

        if let symbol = item.badgeSymbol {
            let configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            badgeView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
            badgeView.isHidden = false
        } else {
            badgeView.isHidden = true
        }

        source = item.icon
        if case .symbol = item.icon { iconView.contentTintColor = .secondaryLabelColor } else { iconView.contentTintColor = nil }
        if let image = IconCache.shared.cached(item.icon, size: Metrics.iconSize) {
            iconView.image = image
        } else {
            iconView.image = nil
            let wanted = item.icon
            IconCache.shared.load(wanted, size: Metrics.iconSize) { [weak self] image in
                // The row may have been reused for another result by the time the picture is ready.
                if self?.source == wanted { self?.iconView.image = image }
            }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset = Metrics.contentInset
        let icon = Metrics.iconSize
        iconView.frame = NSRect(x: inset, y: (bounds.height - icon) / 2, width: icon, height: icon)

        let kindWidth = kindLabel.stringValue.isEmpty ? 0 : kindLabel.textWidth
        let kindHeight = ceil(kindLabel.intrinsicContentSize.height)
        kindLabel.frame = NSRect(x: bounds.width - inset - kindWidth, y: (bounds.height - kindHeight) / 2,
                                 width: kindWidth, height: kindHeight)

        let left = inset + icon + 10
        var available = kindLabel.frame.minX - 12 - left
        let titleHeight = ceil(titleLabel.intrinsicContentSize.height)
        let titleWidth = min(titleLabel.textWidth, max(0, available))
        titleLabel.frame = NSRect(x: left, y: (bounds.height - titleHeight) / 2, width: titleWidth, height: titleHeight)
        var x = left + titleWidth
        available -= titleWidth

        if !badgeView.isHidden {
            badgeView.frame = NSRect(x: x + 5, y: (bounds.height - 14) / 2, width: 14, height: 14)
            x += 19
            available -= 19
        }
        if !subtitleLabel.isHidden {
            let height = ceil(subtitleLabel.intrinsicContentSize.height)
            let width = min(subtitleLabel.textWidth, max(0, available - 8))
            subtitleLabel.frame = NSRect(x: x + 8, y: (bounds.height - height) / 2 + 0.5, width: width, height: height)
        }
    }
}

extension NSTextField {
    /// The width the whole text needs on one line. `intrinsicContentSize` comes up a few points
    /// short for labels inside a vibrant view, which truncates text that would fit.
    var textWidth: CGFloat {
        guard !stringValue.isEmpty, let font else { return 0 }
        return ceil((stringValue as NSString).size(withAttributes: [.font: font]).width) + 6
    }
}
