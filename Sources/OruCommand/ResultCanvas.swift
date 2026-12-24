import AppKit

/// A view that draws only the part of its content that is in view and scrolls by itself.
///
/// The results are drawn straight into this one view. A row of labels and image views costs
/// about a millisecond to lay out and composite; drawing the same row here costs a few
/// microseconds, which is what keeps a keystroke inside one frame with a full clipboard history
/// or two thousand emoji. Content coordinates start at the top and run down.
class ResultCanvas: NSView {
    /// The full height of the content. The part in view is `viewportHeight` tall.
    var contentHeight: CGFloat = 0
    private(set) var offset: CGFloat = 0

    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }
    override var isOpaque: Bool { false }

    /// The height the panel gives this view: known from the content alone, so scrolling can be
    /// worked out before the panel has resized.
    var viewportHeight: CGFloat { min(contentHeight, Metrics.maxListHeight) }
    var visibleContent: NSRect { NSRect(x: 0, y: offset, width: bounds.width, height: viewportHeight) }

    func scroll(to y: CGFloat) {
        let clamped = min(max(0, y), max(0, contentHeight - viewportHeight)).rounded()
        guard clamped != offset else { return }
        offset = clamped
        needsDisplay = true
        didScroll()
    }

    func didScroll() {}

    /// Scrolls just far enough to bring this part of the content into view.
    func reveal(_ rect: NSRect) {
        if rect.minY < offset {
            scroll(to: rect.minY)
        } else if rect.maxY > offset + viewportHeight {
            scroll(to: rect.maxY - viewportHeight)
        }
    }

    func invalidate(_ rect: NSRect) {
        setNeedsDisplay(rect.offsetBy(dx: 0, dy: -offset))
    }

    func contentPoint(for event: NSEvent) -> NSPoint {
        let point = convert(event.locationInWindow, from: nil)
        return NSPoint(x: point.x, y: point.y + offset)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        // A mouse wheel reports lines, a trackpad points.
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
        scroll(to: offset - delta)
    }

    final override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: 0, y: -offset)
        drawContent(in: dirtyRect.offsetBy(dx: 0, dy: offset))
        context.restoreGState()
    }

    func drawContent(in rect: NSRect) {}

    // MARK: Drawing helpers

    private static let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    static func attributes(_ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .paragraphStyle: truncating]
    }

    /// Draws one line of text, vertically centred on `midY`, cut with an ellipsis at `maxWidth`.
    /// Returns the width it took.
    @discardableResult
    static func draw(_ text: String, attributes: [NSAttributedString.Key: Any], x: CGFloat, midY: CGFloat,
                     maxWidth: CGFloat, alignRight: Bool = false) -> CGFloat {
        guard !text.isEmpty, maxWidth > 4 else { return 0 }
        let string = text as NSString
        let size = string.size(withAttributes: attributes)
        let width = min(ceil(size.width), maxWidth)
        let rect = NSRect(x: alignRight ? x - width : x, y: (midY - size.height / 2).rounded(), width: width, height: ceil(size.height))
        string.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        return width
    }

    private var tinted: [String: NSImage] = [:]

    /// An SF Symbol in a label colour, which follows light and dark as it is drawn.
    func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> NSImage? {
        let key = "\(name)|\(pointSize)|\(weight.rawValue)|\(color.hash)"
        if let image = tinted[key] { return image }
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        tinted[key] = image
        return image
    }

    static func drawCentred(_ image: NSImage, in rect: NSRect) {
        let size = image.size
        let target = NSRect(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded(),
                            width: size.width, height: size.height)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
