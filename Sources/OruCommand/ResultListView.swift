import AppKit

/// The result list: one line per result, with optional section headers. See `ResultCanvas` for
/// why it draws its rows itself.
final class ResultListView: ResultCanvas, ResultsPresenter {
    private enum Row {
        case header(String)
        case item(Int)
    }

    private var rows: [Row] = []
    private var rowTops: [CGFloat] = []
    private var items: [ResultItem] = []
    private var rowOfItem: [Int] = []
    private var selected: Int?
    private var hintPrefix: String?

    var onActivate: ((ResultItem, Bool) -> Void)?
    var onSelectionChange: (() -> Void)?

    private static let titleFont = NSFont.systemFont(ofSize: 14)
    private static let subtitleFont = NSFont.systemFont(ofSize: 13)
    private static let kindFont = NSFont.systemFont(ofSize: 12)
    private static let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    // MARK: ResultsPresenter

    func show(_ sections: [ResultSection]) {
        rows.removeAll(keepingCapacity: true)
        rowTops.removeAll(keepingCapacity: true)
        items.removeAll(keepingCapacity: true)
        rowOfItem.removeAll(keepingCapacity: true)
        var y = Metrics.listPadding
        for section in sections where !section.items.isEmpty {
            if let title = section.title {
                rows.append(.header(title))
                rowTops.append(y)
                y += Metrics.headerHeight
            }
            for item in section.items {
                rowOfItem.append(rows.count)
                rows.append(.item(items.count))
                rowTops.append(y)
                items.append(item)
                y += Metrics.rowHeight
            }
        }
        contentHeight = items.isEmpty ? 0 : y + Metrics.listPadding
        selected = items.isEmpty ? nil : 0
        scroll(to: 0)
        needsDisplay = true
    }

    var selectedItem: ResultItem? { selected.map { items[$0] } }
    var allItems: [ResultItem] { items }
    var isEmpty: Bool { items.isEmpty }
    var preferredHeight: CGFloat { viewportHeight }

    func move(_ direction: MoveDirection) {
        guard let current = selected, !items.isEmpty else { return }
        switch direction {
        case .down: select(current + 1 < items.count ? current + 1 : 0)
        case .up: select(current > 0 ? current - 1 : items.count - 1)
        case .left, .right: return
        }
        onSelectionChange?()
    }

    func select(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        select(index)
    }

    func visibleItem(_ number: Int) -> ResultItem? {
        let visible = visibleItemIndexes()
        return number < visible.count ? items[visible[number]] : nil
    }

    func setRowHints(_ prefix: String?) {
        guard prefix != hintPrefix else { return }
        hintPrefix = prefix
        needsDisplay = true
    }

    // MARK: Rows

    private func frame(ofRow row: Int) -> NSRect {
        let height: CGFloat
        if case .header = rows[row] { height = Metrics.headerHeight } else { height = Metrics.rowHeight }
        return NSRect(x: 0, y: rowTops[row], width: bounds.width, height: height)
    }

    private func select(_ index: Int) {
        if let selected { invalidate(frame(ofRow: rowOfItem[selected])) }
        selected = index
        let row = rowOfItem[index]
        var rect = frame(ofRow: row)
        invalidate(rect)
        // Bring a section header along when moving up to the first row under it, and the
        // padding at either end of the list.
        if row > 0, case .header = rows[row - 1] { rect = rect.union(frame(ofRow: row - 1)) }
        if rect.minY <= Metrics.listPadding + Metrics.headerHeight { rect.origin.y = 0; rect.size.height += Metrics.listPadding }
        if row == rows.count - 1 { rect.size.height += Metrics.listPadding }
        reveal(rect)
        if hintPrefix != nil { needsDisplay = true }
    }

    override func didScroll() {
        // The row shortcuts count from the first row in view.
    }

    /// Item indexes of the rows that are fully in view, top to bottom.
    private func visibleItemIndexes() -> [Int] {
        let visible = visibleContent
        var indexes: [Int] = []
        for (index, row) in rowOfItem.enumerated() {
            let rect = frame(ofRow: row)
            if rect.minY >= visible.minY - 1, rect.maxY <= visible.maxY + 1 { indexes.append(index) }
            if rect.minY > visible.maxY { break }
        }
        return indexes
    }

    override func mouseDown(with event: NSEvent) {
        let point = contentPoint(for: event)
        guard let row = rows.indices.first(where: { frame(ofRow: $0).contains(point) }),
              case .item(let index) = rows[row] else { return }
        select(index)
        onSelectionChange?()
        onActivate?(items[index], event.modifierFlags.contains(.command))
    }

    // MARK: Drawing

    override func drawContent(in rect: NSRect) {
        let hints: [Int: Int]
        if hintPrefix != nil {
            hints = Dictionary(uniqueKeysWithValues: visibleItemIndexes().prefix(9).enumerated().map { ($1, $0 + 1) })
        } else {
            hints = [:]
        }
        for row in rows.indices {
            let frame = frame(ofRow: row)
            if frame.maxY < rect.minY { continue }
            if frame.minY > rect.maxY { break }
            switch rows[row] {
            case .header(let title):
                ResultCanvas.draw(title, attributes: ResultCanvas.attributes(ResultListView.headerFont, .secondaryLabelColor),
                                  x: Metrics.contentInset, midY: frame.midY + 1, maxWidth: frame.width - Metrics.contentInset * 2)
            case .item(let index):
                draw(items[index], index: index, in: frame, hint: hints[index].map { (hintPrefix ?? "") + String($0) })
            }
        }
    }

    private func draw(_ item: ResultItem, index: Int, in frame: NSRect, hint: String?) {
        if index == selected {
            Palette.selection.setFill()
            NSBezierPath(roundedRect: frame.insetBy(dx: Metrics.selectionInset, dy: 0), xRadius: 8, yRadius: 8).fill()
        }
        let inset = Metrics.contentInset
        let size = Metrics.iconSize
        let iconRect = NSRect(x: inset, y: frame.midY - size / 2, width: size, height: size)
        if case .symbol(let name) = item.icon {
            if let image = symbol(name, pointSize: size * 0.62, color: .secondaryLabelColor) {
                ResultCanvas.drawCentred(image, in: iconRect)
            }
        } else if let image = IconCache.shared.cached(item.icon, size: size) {
            image.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            let wanted = item.id
            IconCache.shared.load(item.icon, size: size) { [weak self] _ in
                // The list may show something else by the time the picture is ready.
                guard let self, index < self.items.count, self.items[index].id == wanted else { return }
                self.invalidate(self.frame(ofRow: self.rowOfItem[index]))
            }
        }

        let right = frame.maxX - inset
        let kindWidth = ResultCanvas.draw(
            hint ?? item.kind,
            attributes: ResultCanvas.attributes(ResultListView.kindFont, hint == nil ? .tertiaryLabelColor : .secondaryLabelColor),
            x: right, midY: frame.midY, maxWidth: 240, alignRight: true)

        var x = inset + size + 10
        var available = right - kindWidth - 12 - x
        let titleWidth = ResultCanvas.draw(item.title, attributes: ResultCanvas.attributes(ResultListView.titleFont, .labelColor),
                                           x: x, midY: frame.midY, maxWidth: available)
        x += titleWidth
        available -= titleWidth
        if let badge = item.badgeSymbol, let image = symbol(badge, pointSize: 10, weight: .semibold, color: .tertiaryLabelColor) {
            ResultCanvas.drawCentred(image, in: NSRect(x: x + 5, y: frame.midY - 7, width: 14, height: 14))
            x += 19
            available -= 19
        }
        if let subtitle = item.subtitle {
            ResultCanvas.draw(subtitle, attributes: ResultCanvas.attributes(ResultListView.subtitleFont, .secondaryLabelColor),
                              x: x + 8, midY: frame.midY + 0.5, maxWidth: available - 8)
        }
    }
}
