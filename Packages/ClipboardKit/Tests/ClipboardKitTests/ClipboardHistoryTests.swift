import XCTest
@testable import ClipboardKit

final class ClipboardHistoryTests: XCTestCase {
    var directory: URL!
    var pasteboard: FakePasteboard!
    var apps: FakeApps!
    var keys: FakeKeystrokes!
    var clock: TestClock!
    var history: ClipboardHistory!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipboardKitTests-\(UUID().uuidString)", isDirectory: true)
        pasteboard = FakePasteboard()
        apps = FakeApps()
        keys = FakeKeystrokes()
        clock = TestClock()
        history = try makeHistory()
    }

    override func tearDownWithError() throws {
        history = nil
        try? FileManager.default.removeItem(at: directory)
    }

    func makeHistory(settings: ClipboardSettings = ClipboardSettings(excludedBundleIDs: [])) throws -> ClipboardHistory {
        let clock = self.clock!
        return try ClipboardHistory(directory: directory, settings: settings, pasteboard: pasteboard,
                                    apps: apps, keystrokes: keys, now: { clock.now })
    }

    @discardableResult
    func copy(_ text: String, advance: TimeInterval = 1) -> CaptureOutcome {
        clock.advance(advance)
        pasteboard.copyText(text)
        return history.checkNow()
    }

    func previews(_ query: String = "") throws -> [String] {
        try history.search(query).map(\.preview)
    }

    // MARK: Recording

    func testRecordsTextWithSourceAndTime() throws {
        guard case .recorded(let id) = copy("hello world") else { return XCTFail("not recorded") }
        let row = try XCTUnwrap(history.search().first)
        XCTAssertEqual(row.id, id)
        XCTAssertEqual(row.kind, .text)
        XCTAssertEqual(row.preview, "hello world")
        XCTAssertEqual(row.sourceApp, SourceApp(bundleID: "com.example.editor", name: "Editor"))
        XCTAssertEqual(row.copiedAt, clock.now)
        XCTAssertFalse(row.isPinned)
        XCTAssertNil(row.thumbnailURL)
    }

    func testUnchangedPasteboardDoesNothing() {
        copy("a")
        XCTAssertEqual(history.checkNow(), .unchanged)
        let reads = pasteboard.contentReads
        XCTAssertEqual(history.checkNow(), .unchanged)
        XCTAssertEqual(pasteboard.contentReads, reads)
    }

    func testDetectsLinks() throws {
        copy("https://example.com/path?q=1")
        copy("see https://example.com for details")
        copy("mailto:someone@example.com")
        let kinds = try history.search().map(\.kind)
        XCTAssertEqual(kinds, [.link, .text, .link])
    }

    func testPreviewIsOneLine() throws {
        copy("  first line\n\n\tsecond   line  \n")
        XCTAssertEqual(try previews(), ["first line second line"])
        copy(String(repeating: "x", count: 1000))
        XCTAssertEqual(try previews().first?.count, ClipboardRow.previewLength)
    }

    func testKeepsRTF() throws {
        let rtf = Data("{\\rtf1 hi}".utf8)
        clock.advance(1)
        pasteboard.copyText("hi", extra: [PasteboardTypes.rtf: rtf])
        guard case .recorded(let id) = history.checkNow() else { return XCTFail() }
        XCTAssertEqual(try history.item(id)?.content, .text("hi", rtf: rtf))
    }

    func testIgnoresEmptyAndUnsupported() throws {
        pasteboard.copyText("   \n ")
        XCTAssertEqual(history.checkNow(), .skippedUnsupported)
        pasteboard.write(items: [["com.example.private": Data([1, 2, 3])]])
        XCTAssertEqual(history.checkNow(), .skippedUnsupported)
        XCTAssertEqual(try history.count(), 0)
    }

    func testSkipsTooLargeText() throws {
        history.settings.maxTextBytes = 10
        XCTAssertEqual(copy("12345678901"), .skippedTooLarge)
        XCTAssertEqual(try history.count(), 0)
    }

    func testRecordsFiles() throws {
        clock.advance(1)
        pasteboard.copyFiles(["/tmp/Quarterly Report.pdf", "/tmp/b.txt"])
        guard case .recorded(let id) = history.checkNow() else { return XCTFail() }
        let row = try XCTUnwrap(history.search("quarterly").first)
        XCTAssertEqual(row.kind, .file)
        XCTAssertEqual(row.preview, "Quarterly Report.pdf and 1 more")
        XCTAssertEqual(try history.item(id)?.content,
                       .files([URL(fileURLWithPath: "/tmp/Quarterly Report.pdf"), URL(fileURLWithPath: "/tmp/b.txt")]))
    }

    func testRecordsImageWithThumbnailOnce() throws {
        let png = makePNG(width: 1200, height: 600)
        clock.advance(1)
        pasteboard.copyImage(png)
        guard case .recorded(let id) = history.checkNow() else { return XCTFail() }
        let row = try XCTUnwrap(history.search().first)
        XCTAssertEqual(row.kind, .image)
        XCTAssertEqual(row.preview, "Image 1200 × 600")
        let thumb = try XCTUnwrap(row.thumbnailURL)
        let thumbSource = try XCTUnwrap(CGImageSourceCreateWithURL(thumb as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(thumbSource, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 256)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 128)
        guard case .image(let url, 1200, 600)? = try history.item(id)?.content else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: url), png)

        // Copying it again reuses the stored files instead of making new ones.
        let modified = try FileManager.default.attributesOfItem(atPath: thumb.path)[.modificationDate] as? Date
        clock.advance(5)
        pasteboard.copyImage(png)
        XCTAssertEqual(history.checkNow(), .movedToTop(id))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: thumb.path)[.modificationDate] as? Date, modified)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("images").path).count, 2)
    }

    // MARK: De-duplication

    func testDuplicateMovesToTop() throws {
        guard case .recorded(let first) = copy("alpha") else { return XCTFail() }
        copy("beta")
        copy("gamma")
        XCTAssertEqual(try previews(), ["gamma", "beta", "alpha"])
        apps.front = SourceApp(bundleID: "com.example.browser", name: "Browser")
        history.checkNow() // a tick passes between switching apps and copying
        XCTAssertEqual(copy("alpha"), .movedToTop(first))
        XCTAssertEqual(try previews(), ["alpha", "gamma", "beta"])
        XCTAssertEqual(try history.count(), 3)
        let row = try XCTUnwrap(history.search().first)
        XCTAssertEqual(row.id, first)
        XCTAssertEqual(row.copiedAt, clock.now)
        XCTAssertEqual(row.sourceApp.bundleID, "com.example.browser")
    }

    func testDuplicateKeepsPin() throws {
        guard case .recorded(let id) = copy("keep") else { return XCTFail() }
        try history.pin(id)
        copy("other")
        copy("keep")
        XCTAssertTrue(try XCTUnwrap(history.search("keep").first).isPinned)
    }

    func testDuplicateFilesAreRecognised() throws {
        clock.advance(1)
        pasteboard.copyFiles(["/tmp/a.txt"])
        guard case .recorded(let id) = history.checkNow() else { return XCTFail() }
        copy("x")
        pasteboard.copyFiles(["/tmp/a.txt"])
        XCTAssertEqual(history.checkNow(), .movedToTop(id))
    }

    // MARK: Limits

    func testCountLimit() throws {
        history.settings.maxItems = 3
        for i in 1...5 { copy("item \(i)") }
        XCTAssertEqual(try previews(), ["item 5", "item 4", "item 3"])
    }

    func testCountLimitExemptsPinned() throws {
        history.settings.maxItems = 2
        guard case .recorded(let pinned) = copy("pinned one") else { return XCTFail() }
        try history.pin(pinned)
        for i in 1...4 { copy("item \(i)") }
        XCTAssertEqual(try previews(), ["item 4", "item 3", "pinned one"])
        // Unpinning brings it under the limit again.
        try history.unpin(pinned)
        XCTAssertEqual(try previews(), ["item 4", "item 3"])
    }

    func testAgeLimitExemptsPinned() throws {
        guard case .recorded(let old) = copy("old pinned") else { return XCTFail() }
        try history.pin(old)
        copy("old plain")
        clock.advance(29 * 86400)
        copy("recent")
        XCTAssertEqual(try history.count(), 3)
        clock.advance(2 * 86400)
        try history.pruneNow()
        XCTAssertEqual(try previews(), ["recent", "old pinned"])
    }

    func testAgeLimitAppliedOnNewCopy() throws {
        copy("ancient")
        clock.advance(31 * 86400)
        copy("fresh")
        XCTAssertEqual(try previews(), ["fresh"])
    }

    func testDefaultLimits() {
        let s = ClipboardSettings()
        XCTAssertEqual(s.maxItems, 500)
        XCTAssertEqual(s.maxAge, 30 * 86400)
    }

    func testPruningDeletesImageFiles() throws {
        history.settings.maxItems = 1
        clock.advance(1)
        pasteboard.copyImage(makePNG(width: 10, height: 10))
        history.checkNow()
        let images = directory.appendingPathComponent("images").path
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: images).count, 2)
        copy("text pushes the image out")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: images).count, 0)
    }

    // MARK: Pin, delete, clear, pause

    func testPinUnpinDelete() throws {
        guard case .recorded(let a) = copy("a"), case .recorded(let b) = copy("b") else { return XCTFail() }
        try history.pin(a)
        XCTAssertEqual(try history.search(ClipboardQuery(pinnedOnly: true)).map(\.id), [a])
        XCTAssertEqual(try history.search(ClipboardQuery(pinnedFirst: true)).map(\.id), [a, b])
        try history.unpin(a)
        XCTAssertEqual(try history.search(ClipboardQuery(pinnedOnly: true)).count, 0)
        try history.delete(b)
        XCTAssertEqual(try history.search().map(\.id), [a])
        XCTAssertNil(try history.item(b))
        XCTAssertThrowsError(try history.delete(b)) { XCTAssertEqual($0 as? ClipboardError, .itemNotFound(b)) }
        XCTAssertThrowsError(try history.pin(9999))
    }

    func testClearAll() throws {
        guard case .recorded(let a) = copy("a") else { return XCTFail() }
        try history.pin(a)
        copy("b")
        clock.advance(1)
        pasteboard.copyImage(makePNG(width: 4, height: 4))
        history.checkNow()
        try history.clearAll(includingPinned: false)
        XCTAssertEqual(try previews(), ["a"])
        try history.clearAll()
        XCTAssertEqual(try history.count(), 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("images").path), [])
    }

    func testPauseAndResume() throws {
        history.pause()
        XCTAssertTrue(history.isPaused)
        let reads = pasteboard.contentReads
        XCTAssertEqual(copy("while paused"), .skippedPaused)
        XCTAssertEqual(pasteboard.contentReads, reads, "content must not be read while paused")
        pasteboard.copyText("also paused")
        history.resume()
        XCTAssertEqual(history.checkNow(), .unchanged, "copies made while paused are not recorded after resume")
        guard case .recorded = copy("after resume") else { return XCTFail() }
        XCTAssertEqual(try previews(), ["after resume"])
    }

    // MARK: Secrets and exclusions

    func testSkipsConcealedTransientAndAutoGenerated() throws {
        for (marker, outcome) in [
            (PasteboardTypes.concealed, CaptureOutcome.skippedConcealed),
            ("com.agilebits.onepassword", .skippedConcealed),
            (PasteboardTypes.transient, .skippedTransient),
            (PasteboardTypes.autoGenerated, .skippedTransient),
            ("de.petermaurer.TransientPasteboardType", .skippedTransient),
        ] {
            let reads = pasteboard.contentReads
            pasteboard.copyText("secret-\(marker)", extra: [marker: Data()])
            XCTAssertEqual(history.checkNow(), outcome, marker)
            XCTAssertEqual(pasteboard.contentReads, reads, "\(marker): content must not be read")
        }
        XCTAssertEqual(try history.count(), 0)
        XCTAssertEqual(try history.search("secret").count, 0)
    }

    func testExcludesFrontmostApp() throws {
        history.settings.excludedBundleIDs = ["com.example.vault"]
        apps.front = SourceApp(bundleID: "com.example.vault", name: "Vault")
        let reads = pasteboard.contentReads
        XCTAssertEqual(copy("hunter2"), .skippedExcludedApp("com.example.vault"))
        XCTAssertEqual(pasteboard.contentReads, reads)
        apps.front = SourceApp(bundleID: "com.example.editor", name: "Editor")
        history.checkNow() // a tick passes between switching apps and copying
        guard case .recorded = copy("fine") else { return XCTFail() }
        XCTAssertEqual(try previews(), ["fine"])
    }

    func testExcludesAppNamedBySourceMarker() throws {
        history.settings.excludedBundleIDs = ["com.example.vault"]
        // The vault copies in the background while another app is in front.
        pasteboard.copyText("hunter2", extra: [PasteboardTypes.source: Data("com.example.vault".utf8)])
        XCTAssertEqual(history.checkNow(), .skippedExcludedApp("com.example.vault"))
        // The marker also sets the source app of recorded items.
        pasteboard.copyText("ok", extra: [PasteboardTypes.source: Data("com.example.mail".utf8)])
        guard case .recorded = history.checkNow() else { return XCTFail() }
        XCTAssertEqual(try history.search().first?.sourceApp,
                       SourceApp(bundleID: "com.example.mail", name: "App com.example.mail"))
    }

    func testSuggestedExclusionsAreDefault() {
        XCTAssertTrue(ClipboardSettings().excludedBundleIDs.contains("com.apple.Passwords"))
    }

    // MARK: Search

    func testSearch() throws {
        copy("The quick brown fox")
        copy("Crème brûlée recipe")
        copy("https://swift.org/documentation")
        copy("QUICK SORT in Swift")
        XCTAssertEqual(try previews("quick"), ["QUICK SORT in Swift", "The quick brown fox"])
        XCTAssertEqual(try previews("creme brulee"), ["Crème brûlée recipe"], "diacritics are ignored")
        XCTAssertEqual(try previews("swift sort"), ["QUICK SORT in Swift"], "every word must match")
        XCTAssertEqual(try previews("sort swift"), ["QUICK SORT in Swift"], "word order does not matter")
        XCTAssertEqual(try previews("swift"), ["QUICK SORT in Swift", "https://swift.org/documentation"])
        XCTAssertEqual(try previews("nothing-like-this"), [])
        XCTAssertEqual(try previews("%"), [], "LIKE wildcards are literal")
        XCTAssertEqual(try history.search(ClipboardQuery(text: "swift", kinds: [.link])).map(\.kind), [.link])
        XCTAssertEqual(try history.search("", limit: 2).count, 2)
    }

    func testSearchFindsTextBeyondPreview() throws {
        copy(String(repeating: "filler ", count: 100) + "needle")
        XCTAssertEqual(try history.search("needle").count, 1)
    }

    func testSearchPerformanceWith500Items() throws {
        var words = ["invoice", "meeting", "password", "swift", "deploy", "kubernetes", "recipe", "travel"]
        for i in 0..<500 {
            words.shuffle()
            pasteboard.copyText("\(words.prefix(4).joined(separator: " ")) item \(i) " + String(repeating: "lorem ipsum ", count: i % 40))
            history.checkNow()
        }
        XCTAssertEqual(try history.count(), 500)
        let queries = ["", "s", "sw", "swi", "swif", "swift", "swift d", "swift de", "swift deploy", "zzz"]
        var worst: TimeInterval = 0
        for _ in 0..<5 {
            for q in queries {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = try history.search(q)
                worst = max(worst, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
            }
        }
        // Debug builds are slower than release; the demo's bench reports release numbers.
        XCTAssertLessThan(worst, 0.020, "worst search took \(worst * 1000) ms")
    }

    // MARK: Restoring

    func testCopyBackIsNotRecordedAgainAndMovesToTop() throws {
        guard case .recorded(let a) = copy("first") else { return XCTFail() }
        copy("second")
        clock.advance(1)
        try history.copyToPasteboard(a)
        XCTAssertEqual(pasteboard.currentText, "first")
        XCTAssertTrue(pasteboard.types().contains(PasteboardTypes.ownWriteMarker))
        XCTAssertEqual(history.checkNow(), .unchanged)
        XCTAssertEqual(try previews(), ["first", "second"])
        XCTAssertEqual(try history.count(), 2)
    }

    func testOwnMarkerSkippedEvenIfChangeCountMissed() {
        pasteboard.write(items: [[PasteboardTypes.plainText: Data("x".utf8), PasteboardTypes.ownWriteMarker: Data()]])
        XCTAssertEqual(history.checkNow(), .skippedOwnWrite)
    }

    func testCopyBackImageAndFiles() throws {
        let png = makePNG(width: 8, height: 8)
        clock.advance(1)
        pasteboard.copyImage(png)
        guard case .recorded(let image) = history.checkNow() else { return XCTFail() }
        clock.advance(1)
        pasteboard.copyFiles(["/tmp/one.txt", "/tmp/two.txt"])
        guard case .recorded(let files) = history.checkNow() else { return XCTFail() }

        try history.copyToPasteboard(image)
        XCTAssertEqual(pasteboard.items.first?[PasteboardTypes.png], png)
        XCTAssertNil(pasteboard.items.first?[PasteboardTypes.tiff], "no TIFF is made on the main thread")
        try history.copyToPasteboard(files)
        XCTAssertEqual(pasteboard.fileURLs().map(\.path), ["/tmp/one.txt", "/tmp/two.txt"])
        XCTAssertEqual(history.checkNow(), .unchanged)
    }

    func testPasteWithoutPermissionCopiesAndThrows() throws {
        guard case .recorded(let a) = copy("paste me") else { return XCTFail() }
        copy("other")
        keys.canPostEvents = false
        XCTAssertFalse(history.canPaste)
        XCTAssertThrowsError(try history.paste(a)) {
            XCTAssertEqual($0 as? ClipboardError, .accessibilityNotGranted)
        }
        XCTAssertEqual(pasteboard.currentText, "paste me", "still copied so the user can press ⌘V")
        XCTAssertEqual(keys.pastes, 0)
    }

    func testPasteWithPermission() throws {
        guard case .recorded(let a) = copy("paste me") else { return XCTFail() }
        keys.canPostEvents = true
        try history.paste(a)
        XCTAssertEqual(keys.pastes, 1)
        XCTAssertEqual(pasteboard.currentText, "paste me")
        XCTAssertEqual(history.checkNow(), .unchanged)
    }

    func testCopyMissingItemThrows() {
        XCTAssertThrowsError(try history.copyToPasteboard(42)) { XCTAssertEqual($0 as? ClipboardError, .itemNotFound(42)) }
    }

    // MARK: Storage

    func testFilesAreOwnerOnly() throws {
        clock.advance(1)
        pasteboard.copyImage(makePNG(width: 4, height: 4))
        history.checkNow()
        copy("text")
        let fm = FileManager.default
        func mode(_ path: String) throws -> Int {
            (try fm.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }
        XCTAssertEqual(try mode(directory.path), 0o700)
        XCTAssertEqual(try mode(directory.appendingPathComponent("images").path), 0o700)
        for name in try fm.contentsOfDirectory(atPath: directory.path) where name.hasPrefix("clipboard.sqlite") {
            XCTAssertEqual(try mode(directory.appendingPathComponent(name).path), 0o600, name)
        }
        for name in try fm.contentsOfDirectory(atPath: directory.appendingPathComponent("images").path) {
            XCTAssertEqual(try mode(directory.appendingPathComponent("images/\(name)").path), 0o600, name)
        }
    }

    func testPersistsAcrossReopen() throws {
        guard case .recorded(let a) = copy("persisted") else { return XCTFail() }
        try history.pin(a)
        history = nil
        history = try makeHistory()
        let row = try XCTUnwrap(history.search().first)
        XCTAssertEqual(row.preview, "persisted")
        XCTAssertTrue(row.isPinned)
    }

    func testRemovesOrphanedImageFilesOnOpen() throws {
        let images = directory.appendingPathComponent("images")
        try Data([1]).write(to: images.appendingPathComponent("stray.png"))
        history = nil
        history = try makeHistory()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: images.path), [])
    }

    // MARK: Change signal and monitoring

    func testChangeNotification() throws {
        let added = expectation(forNotification: ClipboardHistory.didChangeNotification, object: history) { note in
            if case .added? = note.userInfo?[ClipboardHistory.changeKey] as? ClipboardChange { return true }
            return false
        }
        let before = history.revision
        // Record from a background thread; the notification must arrive on the main thread.
        DispatchQueue.global().async {
            self.pasteboard.copyText("notify me")
            self.history.checkNow()
        }
        wait(for: [added], timeout: 2)
        XCTAssertGreaterThan(history.revision, before)
    }

    func testTimerRecordsCopies() throws {
        history.settings.pollInterval = 0.1
        history.startMonitoring()
        XCTAssertTrue(history.isMonitoring)
        pasteboard.copyText("from the timer")
        let deadline = Date().addingTimeInterval(3)
        while try history.count() == 0, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        history.stopMonitoring()
        XCTAssertFalse(history.isMonitoring)
        XCTAssertEqual(try previews(), ["from the timer"])
    }

    func testExistingContentNotRecordedOnStart() throws {
        pasteboard.copyText("there before launch")
        history = try makeHistory()
        history.startMonitoring()
        defer { history.stopMonitoring() }
        XCTAssertEqual(history.checkNow(), .unchanged)
    }

    func testAccessStatePassThrough() {
        pasteboard.accessState = .alwaysDeny
        XCTAssertEqual(history.pasteboardAccess, .alwaysDeny)
    }
}
