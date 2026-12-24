import AppKit

/// Results as a grid of square cells, each showing only its picture. One view draws every cell
/// itself, so two thousand emoji cost no more than the ones in view.
final class ResultGridView: NSView, ResultsPresenter {
    var columns = 12 { didSet { if columns != oldValue { canvas.columns = columns } } }
    private let scroll = NSScrollView()
    private let canvas = GridCanvas()

    var onActivate: ((ResultItem, Bool) -> Void)?
    var onSelectionChange: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        canvas.columns = columns
        canvas.onClick = { [weak self] index, secondary in
            guard let self else { return }
            self.canvas.selected = index
            self.onSelectionChange?()
            self.onActivate?(self.canvas.items[index], secondary)
        }
        scroll.documentView = canvas
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.autoresizingMask = [.width, .height]
        scroll.frame = bounds
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ sections: [ResultSection]) {
        canvas.set(sections, width: Metrics.width)
        canvas.scroll(.zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    var selectedItem: ResultItem? { canvas.selected.map { canvas.items[$0] } }
    var allItems: [ResultItem] { canvas.items }
    var isEmpty: Bool { canvas.items.isEmpty }
    var preferredHeight: CGFloat { min(canvas.frame.height, Metrics.maxListHeight) }

    func select(id: String) {
        guard let index = canvas.items.firstIndex(where: { $0.id == id }) else { return }
        canvas.selected = index
        canvas.scrollToSelection()
    }

    func move(_ direction: MoveDirection) {
        guard let current = canvas.selected else { return }
        let target = canvas.neighbour(of: current, direction)
        guard target != current else { return }
        canvas.selected = target
        canvas.scrollToSelection()
        onSelectionChange?()
    }

    func visibleItem(_ number: Int) -> ResultItem? {
        let visible = canvas.visibleRect
        var count = 0
        for (index, cell) in canvas.cells.enumerated() where visible.contains(cell.frame) {
            if count == number { return canvas.items[index] }
            count += 1
        }
        return nil
    }

    func setRowHints(_ prefix: String?) {}
}

private final class GridCanvas: NSView {
    struct Cell {
        let frame: NSRect
        let row: Int
        let column: Int
    }

    var columns = 12
    private(set) var items: [ResultItem] = []
    private(set) var cells: [Cell] = []
    private var headers: [(title: String, frame: NSRect)] = []
    private var rowStarts: [Int] = []
    var onClick: ((Int, Bool) -> Void)?

    var selected: Int? {
        didSet {
            guard selected != oldValue else { return }
            if let oldValue, oldValue < cells.count { setNeedsDisplay(cells[oldValue].frame) }
            if let selected { setNeedsDisplay(cells[selected].frame) }
        }
    }

    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }

    private static let inset: CGFloat = 10
    private static let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    func set(_ sections: [ResultSection], width: CGFloat) {
        items.removeAll(keepingCapacity: true)
        cells.removeAll(keepingCapacity: true)
        headers.removeAll(keepingCapacity: true)
        rowStarts.removeAll(keepingCapacity: true)

        let side = floor((width - GridCanvas.inset * 2) / CGFloat(columns))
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
        selected = nil
        frame = NSRect(x: 0, y: 0, width: width, height: items.isEmpty ? 0 : y + Metrics.listPadding)
        selected = items.isEmpty ? nil : 0
        needsDisplay = true
    }

    func neighbour(of index: Int, _ direction: MoveDirection) -> Int {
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

    func scrollToSelection() {
        guard let selected else { return }
        var rect = cells[selected].frame.insetBy(dx: 0, dy: -Metrics.listPadding)
        // Bring the section header along with the first row under it.
        if let header = headers.first(where: { abs($0.frame.maxY - cells[selected].frame.minY) < 1 }) {
            rect = rect.union(header.frame)
        }
        if cells[selected].row == 0 { rect.origin.y = 0 }
        scrollToVisible(rect)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = cells.firstIndex(where: { $0.frame.contains(point) }) else { return }
        onClick?(index, event.modifierFlags.contains(.command))
    }

    override func draw(_ dirtyRect: NSRect) {
        for header in headers where header.frame.intersects(dirtyRect) {
            let attributes: [NSAttributedString.Key: Any] = [.font: GridCanvas.headerFont, .foregroundColor: NSColor.tertiaryLabelColor]
            let size = (header.title as NSString).size(withAttributes: attributes)
            (header.title as NSString).draw(at: NSPoint(x: header.frame.minX, y: header.frame.midY - size.height / 2), withAttributes: attributes)
        }
        guard let side = cells.first?.frame.width else { return }
        let font = NSFont.systemFont(ofSize: (side * 0.56).rounded())
        for (index, cell) in cells.enumerated() where cell.frame.intersects(dirtyRect) {
            if index == selected {
                Palette.selection.setFill()
                NSBezierPath(roundedRect: cell.frame.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9).fill()
            }
            switch items[index].icon {
            case .text(let text):
                let string = NSAttributedString(string: text, attributes: [.font: font])
                let size = string.size()
                string.draw(at: NSPoint(x: cell.frame.midX - size.width / 2, y: cell.frame.midY - size.height / 2))
            default:
                let size = (side * 0.6).rounded()
                let rect = NSRect(x: cell.frame.midX - size / 2, y: cell.frame.midY - size / 2, width: size, height: size)
                if let image = IconCache.shared.cached(items[index].icon, size: size) {
                    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                } else {
                    IconCache.shared.load(items[index].icon, size: size) { [weak self] _ in self?.setNeedsDisplay(cell.frame) }
                }
            }
        }
    }
}
