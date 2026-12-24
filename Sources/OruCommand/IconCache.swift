import AppKit

/// Row pictures, drawn once at the size the list needs and kept as small bitmaps. A full app
/// icon holds every size up to 1024 px; keeping only the one we draw keeps memory flat.
final class IconCache {
    static let shared = IconCache()

    private struct Key: Hashable {
        let source: IconSource
        let size: Int
    }

    private var images: [Key: NSImage] = [:]
    /// Emoji pictures in the order they were drawn. There are thousands of emoji and a person
    /// sees a few screens of them, so only the latest are kept.
    private var glyphKeys: [Key] = []
    private static let glyphLimit = 160
    private var waiting: [Key: [(NSImage) -> Void]] = [:]
    private let queue = DispatchQueue(label: "io.nesin.OruCommand.icons", qos: .userInitiated)
    private var generation = 0

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.removeAll() }
    }

    func removeAll() {
        images.removeAll()
        glyphKeys.removeAll()
        generation += 1
    }

    /// The picture if it is ready, without doing any work.
    func cached(_ source: IconSource, size: CGFloat) -> NSImage? {
        if case .symbol(let name) = source { return symbol(name, size: size) }
        return images[Key(source: source, size: Int(size))]
    }

    /// Loads in the background and calls back on the main thread. Calls back at once if cached.
    func load(_ source: IconSource, size: CGFloat, completion: @escaping (NSImage) -> Void) {
        if let image = cached(source, size: size) { return completion(image) }
        let key = Key(source: source, size: Int(size))
        if waiting[key] != nil {
            waiting[key]?.append(completion)
            return
        }
        waiting[key] = [completion]
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let generation = self.generation
        queue.async {
            let image = IconCache.render(source, size: size, scale: scale)
            DispatchQueue.main.async {
                if generation == self.generation {
                    self.images[key] = image
                    if case .text = source { self.remember(glyph: key) }
                }
                self.waiting.removeValue(forKey: key)?.forEach { $0(image) }
            }
        }
    }

    /// Drops the emoji pictures. They are quick to draw again and a few megabytes to keep.
    func removeGlyphs() {
        glyphKeys.forEach { images.removeValue(forKey: $0) }
        glyphKeys.removeAll()
    }

    private func remember(glyph key: Key) {
        glyphKeys.append(key)
        guard glyphKeys.count > IconCache.glyphLimit else { return }
        let dropped = glyphKeys.prefix(IconCache.glyphLimit / 4)
        dropped.forEach { images.removeValue(forKey: $0) }
        glyphKeys.removeFirst(dropped.count)
    }

    /// Loads ahead of time so the first frame that shows them is complete.
    func warm(_ sources: [IconSource], size: CGFloat) {
        for source in sources { load(source, size: size) { _ in } }
    }

    private var symbols: [String: NSImage] = [:]

    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        let key = "\(name)@\(Int(size))"
        if let image = symbols[key] { return image }
        let configuration = NSImage.SymbolConfiguration(pointSize: size * 0.62, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        symbols[key] = image
        return image
    }

    private static func render(_ source: IconSource, size: CGFloat, scale: CGFloat) -> NSImage {
        let pixels = Int((size * scale).rounded())
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return NSImage(size: rect.size) }
        bitmap.size = rect.size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        switch source {
        case .file(let path):
            NSWorkspace.shared.icon(forFile: path).draw(in: rect)
        case .bundle(let id):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                NSWorkspace.shared.icon(forFile: url.path).draw(in: rect)
            }
        case .appIcon:
            NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath).draw(in: rect)
        case .image(let path):
            if let image = NSImage(contentsOfFile: path), image.size.width > 0, image.size.height > 0 {
                // Fill the square, cropping the longer side, with gently rounded corners.
                let ratio = max(size / image.size.width, size / image.size.height)
                let drawn = NSSize(width: image.size.width * ratio, height: image.size.height * ratio)
                NSBezierPath(roundedRect: rect, xRadius: size * 0.16, yRadius: size * 0.16).addClip()
                image.draw(in: NSRect(x: (size - drawn.width) / 2, y: (size - drawn.height) / 2,
                                      width: drawn.width, height: drawn.height))
            }
        case .text(let text):
            let side = size * 0.7
            if let glyph = EmojiGlyphs.shared.image(for: text, pixels: Int((side * scale).rounded())) {
                context.cgContext.interpolationQuality = .high
                context.cgContext.draw(glyph, in: CGRect(x: (size - side) / 2, y: (size - side) / 2, width: side, height: side))
                break
            }
            let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: side)])
            let bounds = string.size()
            string.draw(at: NSPoint(x: (size - bounds.width) / 2, y: (size - bounds.height) / 2))
        case .symbol:
            break
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: rect.size)
        image.addRepresentation(bitmap)
        return image
    }
}
