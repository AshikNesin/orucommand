import CoreGraphics
import Foundation
import ImageIO
@testable import ClipboardKit

/// An in-memory pasteboard. `copy…` helpers act like another app copying something.
final class FakePasteboard: PasteboardSource, @unchecked Sendable {
    private var _changeCount = 0
    var changeCount: Int {
        usage.lock(); defer { usage.unlock() }
        return _changeCount
    }
    private(set) var items: [[String: Data]] = []
    /// Number of content reads (string/data/file URLs), to prove skipped items are never read.
    private(set) var contentReads = 0
    var accessState: PasteboardAccessState = .notApplicable
    /// Called once, on the next content read, before it returns: simulates another app writing
    /// between the type checks and the content read.
    var beforeNextContentRead: ((FakePasteboard) -> Void)?
    /// Slows every call down, to widen race windows in threading tests.
    var callDelay: useconds_t = 0
    /// Set when two threads used the pasteboard at the same time.
    private(set) var overlapped = false
    private let usage = NSLock()
    private var users = 0

    private func enter() {
        usage.lock()
        users += 1
        if users > 1 { overlapped = true }
        usage.unlock()
        if callDelay > 0 { usleep(callDelay) }
    }

    private func leave() {
        usage.lock()
        users -= 1
        usage.unlock()
    }

    private func contentRead() {
        contentReads += 1
        if let hook = beforeNextContentRead {
            beforeNextContentRead = nil
            hook(self)
        }
    }

    func types() -> [String] {
        enter(); defer { leave() }
        var seen = Set<String>()
        return items.flatMap { $0.keys.sorted() }.filter { seen.insert($0).inserted }
    }

    func string(forType type: String) -> String? {
        enter(); defer { leave() }
        contentRead()
        return items.first?[type].flatMap { String(data: $0, encoding: .utf8) }
    }

    func data(forType type: String) -> Data? {
        enter(); defer { leave() }
        contentRead()
        return items.first?[type]
    }

    func fileURLs() -> [URL] {
        enter(); defer { leave() }
        contentRead()
        return items.compactMap { $0[PasteboardTypes.fileURL] }
            .compactMap { String(data: $0, encoding: .utf8) }
            .compactMap { URL(string: $0) }
    }

    @discardableResult
    func write(items: [[String: Data]]) -> Int {
        enter(); defer { leave() }
        self.items = items
        return bumpChangeCount()
    }

    /// Changes the count without touching content, like another app writing the same data.
    @discardableResult
    func bumpChangeCount() -> Int {
        usage.lock(); defer { usage.unlock() }
        _changeCount += 1
        return _changeCount
    }

    // Helpers that simulate other apps copying.
    func copyText(_ text: String, extra: [String: Data] = [:]) {
        var item = extra
        item[PasteboardTypes.plainText] = Data(text.utf8)
        write(items: [item])
    }

    func copyFiles(_ paths: [String]) {
        write(items: paths.map { [PasteboardTypes.fileURL: Data(URL(fileURLWithPath: $0).absoluteString.utf8)] })
    }

    func copyImage(_ data: Data, type: String = PasteboardTypes.png, extra: [String: Data] = [:]) {
        var item = extra
        item[type] = data
        write(items: [item])
    }

    var currentText: String? {
        items.first?[PasteboardTypes.plainText].flatMap { String(data: $0, encoding: .utf8) }
    }
}

final class FakeApps: SourceAppProvider, @unchecked Sendable {
    /// Setting it acts like the user switching apps: the activation handler is told.
    var front: SourceApp? = SourceApp(bundleID: "com.example.editor", name: "Editor") {
        didSet { if let front { handler?(front) } }
    }
    /// When false, ``observeActivations(_:)`` returns nil, like a provider that can't track.
    var tracksActivations = true
    /// Called from ``app(bundleID:)``, which ClipboardKit calls after reading the pasteboard
    /// and before storing; lets a test act in that window.
    var onNameLookup: (() -> Void)?
    private var handler: (@Sendable (SourceApp) -> Void)?

    func frontmostApp() -> SourceApp? { front }
    func app(bundleID: String) -> SourceApp {
        onNameLookup?()
        return SourceApp(bundleID: bundleID, name: "App \(bundleID)")
    }
    func observeActivations(_ handler: @escaping @Sendable (SourceApp) -> Void) -> AnyObject? {
        guard tracksActivations else { return nil }
        self.handler = handler
        return NSObject()
    }
}

final class FakeKeystrokes: KeystrokePoster, @unchecked Sendable {
    var canPostEvents = false
    private(set) var pastes = 0
    func postPaste() throws { pastes += 1 }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return current
    }
    func advance(_ seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        current += seconds
    }
}

func makePNG(width: Int, height: Int, red: CGFloat = 1) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: red, green: 0.3, blue: 0.2, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ImageProcessing.encode(ctx.makeImage()!, type: "public.png")!
}

func makeImage(width: Int, height: Int, type: String) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.4, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ImageProcessing.encode(ctx.makeImage()!, type: type)!
}
