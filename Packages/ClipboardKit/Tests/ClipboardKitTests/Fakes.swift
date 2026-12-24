import CoreGraphics
import Foundation
import ImageIO
@testable import ClipboardKit

/// An in-memory pasteboard. `copy…` helpers act like another app copying something.
final class FakePasteboard: PasteboardSource, @unchecked Sendable {
    private(set) var changeCount = 0
    private(set) var items: [[String: Data]] = []
    /// Number of content reads (string/data/file URLs), to prove skipped items are never read.
    private(set) var contentReads = 0
    var accessState: PasteboardAccessState = .notApplicable

    func types() -> [String] {
        var seen = Set<String>()
        return items.flatMap { $0.keys.sorted() }.filter { seen.insert($0).inserted }
    }

    func string(forType type: String) -> String? {
        contentReads += 1
        return items.first?[type].flatMap { String(data: $0, encoding: .utf8) }
    }

    func data(forType type: String) -> Data? {
        contentReads += 1
        return items.first?[type]
    }

    func fileURLs() -> [URL] {
        contentReads += 1
        return items.compactMap { $0[PasteboardTypes.fileURL] }
            .compactMap { String(data: $0, encoding: .utf8) }
            .compactMap { URL(string: $0) }
    }

    @discardableResult
    func write(items: [[String: Data]]) -> Int {
        self.items = items
        changeCount += 1
        return changeCount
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

    func copyImage(_ png: Data) {
        write(items: [[PasteboardTypes.png: png]])
    }

    var currentText: String? {
        items.first?[PasteboardTypes.plainText].flatMap { String(data: $0, encoding: .utf8) }
    }
}

final class FakeApps: SourceAppProvider, @unchecked Sendable {
    var front: SourceApp? = SourceApp(bundleID: "com.example.editor", name: "Editor")
    func frontmostApp() -> SourceApp? { front }
    func app(bundleID: String) -> SourceApp { SourceApp(bundleID: bundleID, name: "App \(bundleID)") }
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
