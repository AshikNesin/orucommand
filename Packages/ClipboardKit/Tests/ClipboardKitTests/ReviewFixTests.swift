import SQLite3
import XCTest
@testable import ClipboardKit

/// Tests for the fixes from the code review (excluded-app tracking, read races, image limits,
/// storage robustness, threading, paste key).
final class ReviewFixTests: XCTestCase {
    var directory: URL!
    var pasteboard: FakePasteboard!
    var apps: FakeApps!
    var keys: FakeKeystrokes!
    var clock: TestClock!
    var history: ClipboardHistory!

    let editor = SourceApp(bundleID: "com.example.editor", name: "Editor")
    let vault = SourceApp(bundleID: "com.example.vault", name: "Vault")
    let browser = SourceApp(bundleID: "com.example.browser", name: "Browser")

    var imagesPath: String { directory.appendingPathComponent("images").path }
    var dbPath: String { directory.appendingPathComponent("clipboard.sqlite").path }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipboardKitReviewTests-\(UUID().uuidString)", isDirectory: true)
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

    func makeHistory(settings: ClipboardSettings = ClipboardSettings(excludedBundleIDs: ["com.example.vault"])) throws -> ClipboardHistory {
        let clock = self.clock!
        return try ClipboardHistory(directory: directory, settings: settings, pasteboard: pasteboard,
                                    apps: apps, keystrokes: keys, now: { clock.now })
    }

    func imageFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: imagesPath).sorted()
    }

    // MARK: 1. Apps frontmost since the last check

    func testExcludedAppSwitchedAwayFromBeforeTheCheckIsSkipped() throws {
        history.checkNow()
        apps.front = vault
        pasteboard.copyText("hunter2")
        apps.front = browser // the user switches away before the next tick
        let reads = pasteboard.contentReads
        XCTAssertEqual(history.checkNow(), .skippedExcludedApp("com.example.vault"))
        XCTAssertEqual(pasteboard.contentReads, reads, "excluded copies are never read")
        XCTAssertEqual(try history.count(), 0)

        // Once a tick has passed with the browser in front, its copies are recorded again.
        XCTAssertEqual(history.checkNow(), .unchanged)
        pasteboard.copyText("fine")
        guard case .recorded = history.checkNow() else { return XCTFail() }
        XCTAssertEqual(try history.search().first?.sourceApp, browser)
    }

    func testCopyIsAttributedToEarliestFrontApp() throws {
        history.checkNow()
        pasteboard.copyText("from the editor")
        apps.front = browser
        guard case .recorded = history.checkNow() else { return XCTFail() }
        XCTAssertEqual(try history.search().first?.sourceApp, editor)
    }

    func testExcludedAppAnywhereInTheWindowIsSkipped() throws {
        history.checkNow()
        apps.front = vault
        apps.front = browser
        apps.front = editor
        pasteboard.copyText("copied in the editor, but the vault was in front since the last tick")
        XCTAssertEqual(history.checkNow(), .skippedExcludedApp("com.example.vault"))
    }

    func testWindowIsResetOnEveryTick() throws {
        apps.front = vault
        XCTAssertEqual(history.checkNow(), .unchanged)
        apps.front = editor
        XCTAssertEqual(history.checkNow(), .unchanged)
        pasteboard.copyText("long after the vault")
        guard case .recorded = history.checkNow() else { return XCTFail() }
        XCTAssertEqual(try history.search().first?.sourceApp, editor)
    }

    func testProviderWithoutTrackingUsesFrontmostAtCheck() throws {
        apps.tracksActivations = false
        history = try makeHistory()
        pasteboard.copyText("x")
        apps.front = browser
        guard case .recorded = history.checkNow() else { return XCTFail() }
        XCTAssertEqual(try history.search().first?.sourceApp, browser)
        apps.front = vault
        pasteboard.copyText("secret")
        XCTAssertEqual(history.checkNow(), .skippedExcludedApp("com.example.vault"))
    }

    // MARK: 2. Content changing between the checks and the read

    func testConcealedItemWrittenDuringReadIsNotStored() throws {
        pasteboard.copyText("public text")
        pasteboard.beforeNextContentRead = { pb in
            pb.copyText("hunter2", extra: [PasteboardTypes.concealed: Data()])
        }
        XCTAssertEqual(history.checkNow(), .skippedConcealed)
        XCTAssertEqual(try history.count(), 0)
        XCTAssertEqual(try history.search("hunter2").count, 0)
        XCTAssertEqual(history.checkNow(), .unchanged)
    }

    func testItemWrittenDuringReadIsRecordedInstead() throws {
        pasteboard.copyText("first")
        pasteboard.beforeNextContentRead = { pb in pb.copyText("second") }
        guard case .recorded = history.checkNow() else { return XCTFail() }
        XCTAssertEqual(try history.search().map(\.preview), ["second"])
    }

    // MARK: 3 and 13. Image limits

    func testPixelCapRejectsHugeImagesBeforeDecoding() throws {
        var settings = history.settings
        settings.maxImagePixels = 100
        history.settings = settings
        pasteboard.copyImage(makePNG(width: 20, height: 20))
        XCTAssertEqual(history.checkNow(), .skippedTooLarge)
        pasteboard.copyImage(makePNG(width: 10, height: 10))
        guard case .recorded = history.checkNow() else { return XCTFail() }
    }

    func testDefaultPixelCap() {
        XCTAssertEqual(ClipboardSettings().maxImagePixels, 50_000_000)
    }

    func testEncodedPNGOverByteLimitIsRejected() throws {
        history.settings.maxImageBytes = 10 // no PNG is that small
        pasteboard.copyImage(makeImage(width: 50, height: 50, type: "public.tiff"), type: PasteboardTypes.tiff)
        XCTAssertEqual(history.checkNow(), .skippedTooLarge)
        XCTAssertEqual(try imageFiles(), [])
    }

    func testUncompressedTIFFGetsLargerRawAllowance() throws {
        let tiff = makeImage(width: 200, height: 200, type: "public.tiff")
        let png = makeImage(width: 200, height: 200, type: "public.png")
        history.settings.maxImageBytes = 20_000
        XCTAssertGreaterThan(tiff.count, 20_000, "test needs an uncompressed TIFF")
        XCTAssertLessThan(png.count, 20_000)
        pasteboard.copyImage(tiff, type: PasteboardTypes.tiff)
        guard case .recorded(let id) = history.checkNow() else { return XCTFail("TIFF rejected") }
        XCTAssertEqual(try history.search().first?.id, id)
        // The same raw size as PNG data is still too large.
        history.settings.maxImageBytes = png.count - 1
        pasteboard.copyImage(png)
        XCTAssertEqual(history.checkNow(), .skippedTooLarge)
    }

    func testRawTIFFLimitFollowsPixelCap() {
        let s = ClipboardSettings()
        XCTAssertEqual(s.rawImageByteLimit(forType: PasteboardTypes.png), 30_000_000)
        XCTAssertEqual(s.rawImageByteLimit(forType: PasteboardTypes.tiff), 201_000_000)
        XCTAssertGreaterThan(s.rawImageByteLimit(forType: PasteboardTypes.tiff), 12_000_000 * 4, "a 12 MP TIFF fits")
    }

    // MARK: 5. Damaged and newer databases

    func testCorruptDatabaseIsRecreated() throws {
        guard case .recorded = copyText("before") else { return XCTFail() }
        history = nil
        try Data(repeating: 0x5A, count: 8192).write(to: URL(fileURLWithPath: dbPath))
        try? Data(repeating: 0x5A, count: 4096).write(to: URL(fileURLWithPath: dbPath + "-wal"))
        history = try makeHistory()
        XCTAssertEqual(try history.count(), 0)
        guard case .recorded = copyText("after") else { return XCTFail() }
        XCTAssertEqual(try history.search().map(\.preview), ["after"])
        let mode = (try FileManager.default.attributesOfItem(atPath: dbPath)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
    }

    func testNewSchemaVersionIsStamped() throws {
        history = nil
        XCTAssertEqual(try userVersion(), 1)
    }

    func testNewerSchemaIsRefusedAndLeftAlone() throws {
        guard case .recorded = copyText("keep me") else { return XCTFail() }
        history = nil
        try withDatabase { try $0.execute("PRAGMA user_version = 2") }
        XCTAssertThrowsError(try makeHistory()) { error in
            guard case .database(let message)? = error as? ClipboardError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("version 2"), message)
        }
        XCTAssertEqual(try userVersion(), 2, "not stamped back to 1")
        try withDatabase { db in
            let n = try db.withStatement("SELECT count(*) FROM items") { try $0.step() ? $0.int(0) : -1 }
            XCTAssertEqual(n, 1, "content kept")
        }
    }

    // MARK: 6. Files deleted only after a successful commit

    func testFailedPruneKeepsImageFiles() throws {
        pasteboard.copyImage(makePNG(width: 8, height: 8))
        guard case .recorded(let image) = history.checkNow() else { return XCTFail() }
        clock.advance(20 * 86400)
        copyText("a")
        copyText("b")
        clock.advance(11 * 86400) // the image is now past 30 days, the texts are not
        // Make deleting text rows fail, so the transaction rolls back after the image row (and,
        // before the fix, its files) was already deleted.
        try withDatabase { try $0.execute("CREATE TRIGGER block BEFORE DELETE ON items WHEN old.kind = 0 BEGIN SELECT RAISE(ABORT, 'blocked'); END") }
        XCTAssertEqual(try imageFiles().count, 2)
        history.settings.maxItems = 1 // prunes, and fails
        XCTAssertThrowsError(try history.pruneNow())
        XCTAssertNotNil(try history.item(image), "rolled back")
        XCTAssertEqual(try imageFiles().count, 2, "files of rolled-back rows stay")
        guard case .image(let url, _, _)? = try history.item(image)?.content else { return XCTFail() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        try withDatabase { try $0.execute("DROP TRIGGER block") }
        try history.pruneNow()
        XCTAssertNil(try history.item(image))
        XCTAssertEqual(try imageFiles(), [])
    }

    // MARK: 7 and 12. Clearing while a capture is in flight

    func testClearDuringCaptureDropsTheItemAndItsFiles() throws {
        apps.onNameLookup = { [unowned self] in
            self.apps.onNameLookup = nil
            try? self.history.clearAll()
        }
        pasteboard.copyImage(makePNG(width: 16, height: 16), extra: [PasteboardTypes.source: Data("com.example.paint".utf8)])
        guard case .failed = history.checkNow() else { return XCTFail("item should be dropped") }
        XCTAssertEqual(try history.count(), 0)
        XCTAssertEqual(try imageFiles(), [], "files written for the dropped item are removed")

        // The next capture is recorded normally.
        pasteboard.copyText("later")
        guard case .recorded = history.checkNow() else { return XCTFail() }
    }

    func testImageFilesWrittenWithoutTemporaryLeftovers() throws {
        pasteboard.copyImage(makePNG(width: 30, height: 20))
        guard case .recorded = history.checkNow() else { return XCTFail() }
        let files = try imageFiles()
        XCTAssertEqual(files.count, 2)
        XCTAssertFalse(files.contains { $0.hasPrefix(".tmp-") })
    }

    // MARK: 8. NUL in text

    func testTextWithNULIsStoredWhole() throws {
        let text = "before\u{0}after"
        guard case .recorded(let id) = copyText(text) else { return XCTFail() }
        XCTAssertEqual(try history.item(id)?.content, .text(text, rtf: nil))
        XCTAssertEqual(try history.search("after").map(\.id), [id])
        try history.copyToPasteboard(id)
        XCTAssertEqual(pasteboard.currentText, text)
    }

    func testEmptyStringBindsAsEmptyNotNull() throws {
        try withDatabase { db in
            let isNull = try db.withStatement("SELECT ? IS NULL, length(?)", [.text(""), .text("")]) { stmt -> Bool in
                _ = try stmt.step()
                return stmt.int(0) != 0
            }
            XCTAssertFalse(isNull)
        }
    }

    // MARK: 9. One thread at a time on the pasteboard

    func testHistoryReadsAndWritesDoNotOverlap() throws {
        guard case .recorded(let id) = copyText("restore me") else { return XCTFail() }
        guard case .recorded(let other) = copyText("other") else { return XCTFail() }
        pasteboard.callDelay = 300
        let done = expectation(description: "writer")
        DispatchQueue.global().async {
            for i in 0..<100 { try? self.history.copyToPasteboard(i % 2 == 0 ? id : other) }
            done.fulfill()
        }
        for _ in 0..<300 {
            // Another app changes the pasteboard (the count only, which is not a tracked use),
            // so each check reads types and content while the writer thread writes.
            pasteboard.bumpChangeCount()
            history.checkNow()
        }
        wait(for: [done], timeout: 30)
        XCTAssertFalse(pasteboard.overlapped, "a read and a write ran at the same time")
    }

    // MARK: 10. Size check before anything else

    func testOversizedTextIsRejectedBeforeTrimming() throws {
        history.settings.maxTextBytes = 10
        XCTAssertEqual(copyText(String(repeating: " ", count: 50)), .skippedTooLarge)
    }

    // MARK: 11. Paste key from the keyboard layout

    func testPasteKeyCodeFollowsLayout() throws {
        guard let us = PasteKey.layoutData(inputSourceID: "com.apple.keylayout.US") else {
            throw XCTSkip("US layout data not available")
        }
        XCTAssertEqual(PasteKey.keyCode(typing: "v", withCommand: true, layoutData: us), 0x09)
        guard let dvorak = PasteKey.layoutData(inputSourceID: "com.apple.keylayout.Dvorak") else {
            throw XCTSkip("Dvorak layout data not available")
        }
        // On Dvorak, "v" is on the key in the ANSI "." position (kVK_ANSI_Period).
        XCTAssertEqual(PasteKey.keyCode(typing: "v", withCommand: true, layoutData: dvorak), 0x2F)
        if let qwertyCmd = PasteKey.layoutData(inputSourceID: "com.apple.keylayout.DVORAK-QWERTYCMD") {
            XCTAssertEqual(PasteKey.keyCode(typing: "v", withCommand: true, layoutData: qwertyCmd), 0x09,
                           "Dvorak – QWERTY ⌘ switches to QWERTY while ⌘ is held")
            XCTAssertEqual(PasteKey.keyCode(typing: "v", withCommand: false, layoutData: qwertyCmd), 0x2F)
        }
    }

    func testCurrentLayoutHasAPasteKey() {
        // Whatever the machine's layout, a V key is found (or the fallback applies).
        let code = PasteKey.currentLayoutData().flatMap { PasteKey.keyCode(typing: "v", withCommand: true, layoutData: $0) }
        XCTAssertNotNil(code ?? PasteKey.ansiV)
    }

    // MARK: Helpers

    @discardableResult
    func copyText(_ text: String) -> CaptureOutcome {
        clock.advance(1)
        pasteboard.copyText(text)
        return history.checkNow()
    }

    func withDatabase(_ body: (SQLiteDatabase) throws -> Void) throws {
        let db = try SQLiteDatabase(path: dbPath)
        defer { db.close() }
        try body(db)
    }

    func userVersion() throws -> Int {
        var version = -1
        try withDatabase { db in
            version = Int(try db.withStatement("PRAGMA user_version") { try $0.step() ? $0.int(0) : -1 })
        }
        return version
    }
}
