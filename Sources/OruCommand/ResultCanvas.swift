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

    static func attributes(_ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color]
    }

    private static var ellipses: [String: CTLine] = [:]

    /// Draws one line of text, vertically centred on `midY`, cut with an ellipsis at `maxWidth`.
    /// Returns the width it took. Core Text directly: the AppKit string drawing calls take
    /// about a millisecond for a long line that needs cutting, this takes a few microseconds.
    @discardableResult
    static func draw(_ text: String, attributes: [NSAttributedString.Key: Any], x: CGFloat, midY: CGFloat,
                     maxWidth: CGFloat, alignRight: Bool = false) -> CGFloat {
        guard !text.isEmpty, maxWidth > 4, let context = NSGraphicsContext.current?.cgContext,
              let font = attributes[.font] as? NSFont, let color = attributes[.foregroundColor] as? NSColor else { return 0 }
        // A row never shows more than this many characters, and laying out costs time per character.
        var shown = text.count > 180 ? String(text.prefix(180)) : text
        if shown.contains(where: \.isNewline) { shown = shown.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") }
        // The colour as it is in this appearance; the label colours differ between light and dark.
        let core: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: font,
            kCTForegroundColorAttributeName as NSAttributedString.Key: color.cgColor,
        ]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: shown, attributes: core))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        var width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        if width > maxWidth || shown.count < text.count {
            let key = "\(font.pointSize)|\(font.fontName)|\(color.cgColor.hashValue)"
            let token = ellipses[key] ?? CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: core))
            if ellipses.count > 32 { ellipses.removeAll() }
            ellipses[key] = token
            if let cut = CTLineCreateTruncatedLine(line, Double(min(width, maxWidth)), .end, token) {
                line = cut
                width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            }
        }
        width = min(ceil(width), maxWidth)
        context.saveGState()
        // The canvas is flipped; text is not.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: alignRight ? x - width : x, y: (midY + (ascent - descent) / 2).rounded())
        CTLineDraw(line, context)
        context.restoreGState()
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
