import AppKit

/// Results as a grid of square cells, each showing only its picture. Only the cells in view are
/// drawn, so two thousand emoji cost no more than the six rows on screen.
final class ResultGridView: ResultCanvas, ResultsPresenter {
    private struct Cell {
        let frame: NSRect
        let row: Int
        let column: Int
    }

    var columns = 12
    private var items: [ResultItem] = []
    private var cells: [Cell] = []
    private var headers: [(title: String, frame: NSRect)] = []
    private var rowStarts: [Int] = []
    private var selected: Int?

    var onActivate: ((ResultItem, Bool) -> Void)?
    var onSelectionChange: (() -> Void)?

    private static let inset: CGFloat = 10
    private static let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    // MARK: ResultsPresenter

    func show(_ sections: [ResultSection]) {
        items.removeAll(keepingCapacity: true)
        cells.removeAll(keepingCapacity: true)
        headers.removeAll(keepingCapacity: true)
        rowStarts.removeAll(keepingCapacity: true)

        let width = Metrics.width
        let side = floor((width - ResultGridView.inset * 2) / CGFloat(columns))
        let left = ((width - side * CGFloat(columns)) / 2).rounded()
        var y = Metrics.listPadding
        var row = 0
        for section in sections where !section.items.isEmpty {
            if let title = section.title {
                headers.append((title, NSRect(x: Metrics.contentInset, y: y, width: width - Metrics.contentInset * 2, height: Metrics.headerHeight)))
                y += Metrics.headerHeight
            }
            for (index, item) in section.items.enumerated() {
                let column = index % columns
                if column == 0 {
                    if index > 0 { y += side; row += 1 }
                    rowStarts.append(items.count)
                }
                cells.append(Cell(frame: NSRect(x: left + CGFloat(column) * side, y: y, width: side, height: side), row: row, column: column))
                items.append(item)
            }
            y += side
            row += 1
        }
        contentHeight = items.isEmpty ? 0 : y + Metrics.listPadding
        selected = items.isEmpty ? nil : 0
        scroll(to: 0)
        needsDisplay = true
    }

    var selectedItem: ResultItem? { selected.map { items[$0] } }
    var allItems: [ResultItem] { items }
    var isEmpty: Bool { items.isEmpty }

    /// Whole rows only: a row cut in half at the bottom edge looks broken in a grid.
    override var viewportHeight: CGFloat {
        guard contentHeight > Metrics.maxListHeight else { return contentHeight }
        var height = Metrics.listPadding
        for start in rowStarts {
            let bottom = cells[start].frame.maxY + Metrics.listPadding
            if bottom > Metrics.maxListHeight { break }
            height = bottom
        }
        return height
    }

    var preferredHeight: CGFloat { viewportHeight }

    func select(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        select(index)
    }

    func move(_ direction: MoveDirection) {
        guard let current = selected else { return }
        let target = neighbour(of: current, direction)
        guard target != current else { return }
        select(target)
        onSelectionChange?()
    }

    func visibleItem(_ number: Int) -> ResultItem? {
        let visible = visibleContent
        var count = 0
        for (index, cell) in cells.enumerated() where visible.contains(cell.frame) {
            if count == number { return items[index] }
            count += 1
        }
        return nil
    }

    func setRowHints(_ prefix: String?) {}

    // MARK: Cells

    private func select(_ index: Int) {
        if let selected { invalidate(cells[selected].frame) }
        selected = index
        let cell = cells[index]
        invalidate(cell.frame)
        var rect = cell.frame.insetBy(dx: 0, dy: -Metrics.listPadding)
        // Bring the section header along with the first row under it.
        if let header = headers.first(where: { abs($0.frame.maxY - cell.frame.minY) < 1 }) { rect = rect.union(header.frame) }
        if cell.row == 0 { rect.origin.y = 0 }
        reveal(rect)
    }

    private func neighbour(of index: Int, _ direction: MoveDirection) -> Int {
        let cell = cells[index]
        switch direction {
        case .left: return max(0, index - 1)
        case .right: return min(items.count - 1, index + 1)
        case .up, .down:
            let row = cell.row + (direction == .down ? 1 : -1)
            guard row >= 0, row < rowStarts.count else { return index }
            let start = rowStarts[row]
            let end = row + 1 < rowStarts.count ? rowStarts[row + 1] : items.count
            return min(start + cell.column, end - 1)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = contentPoint(for: event)
        guard let index = cells.firstIndex(where: { $0.frame.contains(point) }) else { return }
        select(index)
        onSelectionChange?()
        onActivate?(items[index], event.modifierFlags.contains(.command))
    }

    // MARK: Drawing

    override func drawContent(in rect: NSRect) {
        for header in headers where header.frame.intersects(rect) {
            ResultCanvas.draw(header.title, attributes: ResultCanvas.attributes(ResultGridView.headerFont, .secondaryLabelColor),
                              x: header.frame.minX, midY: header.frame.midY + 1, maxWidth: header.frame.width)
        }
        guard let side = cells.first?.frame.width else { return }
        for (index, cell) in cells.enumerated() {
            if cell.frame.maxY < rect.minY { continue }
            if cell.frame.minY > rect.maxY { break }
            guard cell.frame.intersects(rect) else { continue }
            if index == selected {
                Palette.selection.setFill()
                NSBezierPath(roundedRect: cell.frame.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9).fill()
            }
            // Emoji are drawn from small cached bitmaps like any other picture: drawing a colour
            // glyph from the font costs about half a millisecond each, far too slow for a screenful.
            let size = (side * 0.8).rounded()
            let target = NSRect(x: (cell.frame.midX - size / 2).rounded(), y: (cell.frame.midY - size / 2).rounded(), width: size, height: size)
            if let image = IconCache.shared.cached(items[index].icon, size: size) {
                image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                let frame = cell.frame
                IconCache.shared.load(items[index].icon, size: size) { [weak self] _ in self?.invalidate(frame) }
            }
        }
    }
}
