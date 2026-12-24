import AppKit

enum Metrics {
    static let width: CGFloat = 680
    static let searchHeight: CGFloat = 56
    static let rowHeight: CGFloat = 40
    static let headerHeight: CGFloat = 26
    static let listPadding: CGFloat = 6
    static let maxListHeight: CGFloat = rowHeight * 8 + listPadding * 2
    static let footerHeight: CGFloat = 34
    static let cornerRadius: CGFloat = 16
    static let iconSize: CGFloat = 28
    static let selectionInset: CGFloat = 8
    static let contentInset: CGFloat = 18
}

enum Palette {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? dark : light
        }
    }

    static let selection = dynamic(light: NSColor.black.withAlphaComponent(0.075), dark: NSColor.white.withAlphaComponent(0.11))
    static let border = dynamic(light: NSColor.black.withAlphaComponent(0.14), dark: NSColor.white.withAlphaComponent(0.16))
    static let hairline = dynamic(light: NSColor.black.withAlphaComponent(0.09), dark: NSColor.white.withAlphaComponent(0.10))
    static let keycap = dynamic(light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.white.withAlphaComponent(0.11))
    static let footerTint = dynamic(light: NSColor.black.withAlphaComponent(0.025), dark: NSColor.black.withAlphaComponent(0.10))
    static let panelTint = dynamic(light: NSColor.white.withAlphaComponent(0.6), dark: NSColor.black.withAlphaComponent(0.22))
    static let token = dynamic(light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.white.withAlphaComponent(0.12))
}

enum MoveDirection { case up, down, left, right }

/// The part of the panel that shows results: a list or a grid.
protocol ResultsPresenter: NSView {
    func show(_ sections: [ResultSection])
    var selectedItem: ResultItem? { get }
    var allItems: [ResultItem] { get }
    var isEmpty: Bool { get }
    /// The height this content wants, up to the panel's limit.
    var preferredHeight: CGFloat { get }
    func move(_ direction: MoveDirection)
    /// Selects the item with this id, if it is still there.
    func select(id: String)
    /// The item a row shortcut (⌘1–⌘9) points at, counted from the first visible row.
    func visibleItem(_ number: Int) -> ResultItem?
    /// Shows the row shortcut next to each visible row while its modifiers are held.
    func setRowHints(_ prefix: String?)
    var onActivate: ((ResultItem, _ secondary: Bool) -> Void)? { get set }
    var onSelectionChange: (() -> Void)? { get set }
}

// MARK: - Window

final class PanelWindow: NSPanel {
    /// Sees every key press before the search field. Returns true when it handled the key.
    var keyHandler: ((NSEvent) -> Bool)?
    var modifiersHandler: ((NSEvent.ModifierFlags) -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        if event.type == .flagsChanged { modifiersHandler?(event.modifierFlags) }
        super.sendEvent(event)
    }
}

/// The panel's rounded, blurred background with a thin edge line.
final class PanelBackgroundView: NSView {
    let effect = NSVisualEffectView()
    let tint = TintView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = PanelBackgroundView.mask(radius: Metrics.cornerRadius)
        effect.autoresizingMask = [.width, .height]
        effect.frame = bounds
        addSubview(effect)
        tint.autoresizingMask = [.width, .height]
        tint.frame = effect.bounds
        effect.addSubview(tint)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Content goes inside the effect view so that system colours turn vibrant.
    var content: NSView { effect }

    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// A wash of colour over the blur. The system material alone lets too much of a dark window
/// through in light mode (and of a bright one in dark mode) for text to stay easy to read.
final class TintView: NSView {
    var color = Palette.panelTint { didSet { needsDisplay = true } }
    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill(using: .sourceOver)
    }
}

/// Lines drawn over the content: the outer edge and the two separators.
final class PanelLinesView: NSView {
    /// Distances from the top, in points, of horizontal separators.
    var separators: [CGFloat] = [] { didSet { needsDisplay = true } }
    /// A faint tint under the footer.
    var footerHeight: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                   xRadius: Metrics.cornerRadius - 0.5, yRadius: Metrics.cornerRadius - 0.5)
        if footerHeight > 0 {
            NSGraphicsContext.saveGraphicsState()
            outline.addClip()
            Palette.footerTint.setFill()
            NSRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight).fill(using: .sourceOver)
            NSGraphicsContext.restoreGraphicsState()
        }
        Palette.hairline.setFill()
        for y in separators { NSRect(x: 0, y: y, width: bounds.width, height: 1).fill(using: .sourceOver) }
        Palette.border.setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }
}

// MARK: - Search bar

final class SearchField: NSTextField {
    override var acceptsFirstResponder: Bool { true }
    // No focus ring, and the field must never give focus away while the panel is open.
    override var focusRingType: NSFocusRingType { get { .none } set {} }
}

/// The token shown in place of the magnifier while a mode is active: "Clipboard", "Emoji".
final class ModeTokenView: NSView {
    private var title = ""
    private var symbol: NSImage?
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    override var allowsVibrancy: Bool { true }
    override var isFlipped: Bool { true }

    func set(title: String, symbolName: String) {
        self.title = title
        let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        needsDisplay = true
    }

    var fittingWidth: CGFloat {
        let text = (title as NSString).size(withAttributes: [.font: ModeTokenView.font]).width
        return ceil(10 + (symbol == nil ? 0 : 20) + text + 10)
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.token.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        var x: CGFloat = 10
        if let symbol {
            let size = symbol.size
            let rect = NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            symbol.isTemplate = true
            if let tinted = symbol.copy() as? NSImage {
                tinted.lockFocus()
                NSColor.labelColor.set()
                NSRect(origin: .zero, size: size).fill(using: .sourceAtop)
                tinted.unlockFocus()
                tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            x += 20
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: ModeTokenView.font, .foregroundColor: NSColor.labelColor]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}

final class SearchBarView: NSView {
    let field = SearchField()
    private let magnifier = NSImageView()
    private let token = ModeTokenView()
    static let font = NSFont.systemFont(ofSize: 22, weight: .regular)

    override init(frame: NSRect) {
        super.init(frame: frame)
        let configuration = NSImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        magnifier.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        magnifier.contentTintColor = .secondaryLabelColor
        magnifier.imageScaling = .scaleNone
        addSubview(magnifier)

        token.isHidden = true
        addSubview(token)

        field.isBordered = false
        field.drawsBackground = false
        field.font = SearchBarView.font
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.isAutomaticTextCompletionEnabled = false
        field.allowsEditingTextAttributes = false
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func setPlaceholder(_ text: String) {
        field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .font: SearchBarView.font, .foregroundColor: NSColor.tertiaryLabelColor,
        ])
    }

    /// Shows a mode token (or the magnifier when nil) at the leading edge.
    func setMode(title: String?, symbol: String) {
        if let title {
            token.set(title: title, symbolName: symbol)
            token.isHidden = false
            magnifier.isHidden = true
        } else {
            token.isHidden = true
            magnifier.isHidden = false
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset = Metrics.contentInset
        var x = inset
        if token.isHidden {
            magnifier.frame = NSRect(x: x, y: (bounds.height - 24) / 2, width: Metrics.iconSize, height: 24)
            x += Metrics.iconSize + 10
        } else {
            let width = token.fittingWidth
            token.frame = NSRect(x: x - 4, y: (bounds.height - 28) / 2, width: width, height: 28)
            x += width + 6
        }
        let height = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: bounds.width - x - inset, height: height)
    }
}

// MARK: - Footer

/// One line at the bottom: a quiet note on the left, and what ↩ and ⌘↩ will do on the right.
final class FooterView: NSView {
    struct Hint {
        let title: String
        let keycaps: [String]
    }

    var note = "" { didSet { if note != oldValue { needsDisplay = true } } }
    var hints: [Hint] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { true }

    private static let textFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let primaryFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let keyFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    override func draw(_ dirtyRect: NSRect) {
        let inset = Metrics.contentInset
        var right = bounds.width - inset + 4

        // Right to left: the main action last in the array is drawn at the far right.
        for (index, hint) in hints.enumerated().reversed() {
            let isPrimary = index == hints.count - 1
            for cap in hint.keycaps.reversed() {
                let attributes: [NSAttributedString.Key: Any] = [.font: FooterView.keyFont, .foregroundColor: NSColor.labelColor.withAlphaComponent(0.8)]
                let size = (cap as NSString).size(withAttributes: attributes)
                let width = max(22, ceil(size.width) + 10)
                let rect = NSRect(x: right - width, y: (bounds.height - 20) / 2, width: width, height: 20)
                Palette.keycap.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
                (cap as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
                right = rect.minX - 3
            }
            right -= 4
            let attributes: [NSAttributedString.Key: Any] = [
                .font: isPrimary ? FooterView.primaryFont : FooterView.textFont,
                .foregroundColor: isPrimary ? NSColor.labelColor : NSColor.secondaryLabelColor,
            ]
            let size = (hint.title as NSString).size(withAttributes: attributes)
            (hint.title as NSString).draw(at: NSPoint(x: right - size.width, y: (bounds.height - size.height) / 2), withAttributes: attributes)
            right -= size.width + 16
        }

        if !note.isEmpty {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: FooterView.textFont, .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: style,
            ]
            let size = (note as NSString).size(withAttributes: attributes)
            let width = min(size.width, max(0, right - inset))
            (note as NSString).draw(in: NSRect(x: inset, y: (bounds.height - size.height) / 2, width: width, height: size.height),
                                    withAttributes: attributes)
        }
    }
}

/// The message shown in place of results when there are none.
final class EmptyView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    var message: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    static let height: CGFloat = 72

    override func layout() {
        super.layout()
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 24, y: (bounds.height - height) / 2, width: bounds.width - 48, height: height)
    }
}
