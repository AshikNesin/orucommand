import Foundation

/// Clipboard history: watches the pasteboard, stores what is copied, and searches and restores it.
///
/// Threading: every method may be called from any thread. Queries are synchronous and fast
/// (call them on the main thread per keystroke). Monitoring runs on a private background queue.
/// ``copyToPasteboard(_:)`` and ``paste(_:)`` write to the pasteboard on the calling thread;
/// call them on the main thread. ``didChangeNotification`` is always posted on the main thread.
public final class ClipboardHistory: @unchecked Sendable {
    /// Posted on the main thread after history changes. `object` is the history;
    /// `userInfo[ClipboardHistory.changeKey]` is a ``ClipboardChange``.
    public static let didChangeNotification = Notification.Name("ClipboardKit.ClipboardHistory.didChange")
    public static let changeKey = "change"

    /// The folder passed in at creation; holds `clipboard.sqlite` and `images/`.
    public let directory: URL

    private let store: ClipboardStore
    private let pasteboard: PasteboardSource
    private let apps: SourceAppProvider
    private let keystrokes: KeystrokePoster
    private let now: @Sendable () -> Date
    private let queue = DispatchQueue(label: "ClipboardKit.monitor", qos: .utility)

    // Guarded by `stateLock`.
    private let stateLock = NSLock()
    private var _settings: ClipboardSettings
    private var _paused = false
    private var lastChangeCount: Int
    private var timer: DispatchSourceTimer?
    private var lastPrune: Date = .distantPast
    private var _revision = 0
    /// Incremented by ``clearAll(includingPinned:)``; a capture prepared under an older value is dropped.
    private var generation = 0
    /// Apps that were frontmost since the previous check, earliest first, without duplicates.
    private var recentApps: [SourceApp] = []
    /// The app frontmost now, as last reported by the activation observer.
    private var currentApp: SourceApp?

    /// Serialises pasteboard checks (the timer and ``checkNow()``).
    private let pollLock = NSLock()
    /// Held for every use of the pasteboard (a whole check's reads, or a write), so it is never
    /// used from two threads at once. Lock order: `pasteboardLock`, then `stateLock`.
    private let pasteboardLock = NSLock()
    private var activationObservation: AnyObject?

    /// Keeps the activation list bounded if nothing checks the pasteboard for a long time.
    private static let recentAppsLimit = 64

    /// Opens (or creates) the history in `directory`. The folder is created with owner-only
    /// permissions if needed. Monitoring does not start until ``startMonitoring()``.
    ///
    /// - Parameters:
    ///   - pasteboard: defaults to `NSPasteboard.general`.
    ///   - apps: tells which app a copy came from; defaults to `NSWorkspace`.
    ///   - keystrokes: posts ⌘V for ``paste(_:)``.
    ///   - now: the clock, for tests.
    public init(
        directory: URL,
        settings: ClipboardSettings = .default,
        pasteboard: PasteboardSource = SystemPasteboard(),
        apps: SourceAppProvider = WorkspaceSourceAppProvider(),
        keystrokes: KeystrokePoster = SystemKeystrokePoster(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        self.directory = directory
        self.store = try ClipboardStore(directory: directory)
        self.pasteboard = pasteboard
        self.apps = apps
        self.keystrokes = keystrokes
        self.now = now
        self._settings = settings
        self.lastChangeCount = pasteboard.changeCount
        activationObservation = apps.observeActivations { [weak self] app in self?.noteActivation(app) }
        // Seed the list only when activations are tracked; otherwise this value would go stale
        // and the app in front at each check is used instead.
        if activationObservation != nil, let front = apps.frontmostApp() {
            currentApp = front
            recentApps = [front]
        }
        try? prune(force: true)
    }

    deinit {
        timer?.cancel()
        activationObservation = nil
    }

    // MARK: Settings and state

    public var settings: ClipboardSettings {
        get { withState { _settings } }
        set {
            let restart = withState { () -> Bool in
                let changed = _settings.pollInterval != newValue.pollInterval
                _settings = newValue
                return changed && timer != nil
            }
            if restart {
                stopMonitoring()
                startMonitoring()
            }
            try? prune(force: true)
        }
    }

    /// Increments on every change; handy for a UI that caches results.
    public var revision: Int { withState { _revision } }

    /// The system's pasteboard access setting for this app (macOS 15.4+). See README.
    public var pasteboardAccess: PasteboardAccessState { pasteboard.accessState }

    /// True while Accessibility permission (needed by ``paste(_:)``) is granted.
    public var canPaste: Bool { keystrokes.canPostEvents }

    // MARK: Monitoring

    /// Starts checking the pasteboard every ``ClipboardSettings/pollInterval`` seconds. Whatever is
    /// on the pasteboard already is not recorded. Calling it twice does nothing.
    public func startMonitoring() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard timer == nil else { return }
        lastChangeCount = pasteboard.changeCount
        resetRecentApps()
        let interval = max(0.1, _settings.pollInterval)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval,
                       leeway: .milliseconds(Int(interval * 500)))
        timer.setEventHandler { [weak self] in self?.poll() }
        self.timer = timer
        timer.resume()
    }

    /// Stops the timer. Copies made while stopped are not recorded.
    public func stopMonitoring() {
        stateLock.lock()
        let timer = self.timer
        self.timer = nil
        stateLock.unlock()
        timer?.cancel()
    }

    public var isMonitoring: Bool { withState { timer != nil } }

    /// Stops recording without stopping the timer. Copies made while paused are never recorded,
    /// even after ``resume()``. The pasteboard's content is not read while paused.
    public func pause() { withState { _paused = true } }
    public func resume() {
        withState {
            _paused = false
            lastChangeCount = pasteboard.changeCount
            resetRecentApps()
        }
    }
    public var isPaused: Bool { withState { _paused } }

    /// Checks the pasteboard once, right now, on the calling thread. The timer calls this; tests
    /// and the demo call it directly.
    @discardableResult
    public func checkNow() -> CaptureOutcome {
        pollLock.lock()
        defer { pollLock.unlock() }

        // Every app that was in front since the previous check, since the copy could have been
        // made in any of them.
        var candidates = takeRecentApps()
        for _ in 0..<3 {
            switch readPasteboard(candidates: &candidates) {
            case .done(let outcome):
                return outcome
            case .changedDuringRead:
                // Another app wrote while we were reading, so the content may not match the
                // types we checked. Discard it and check the new item from the start.
                continue
            case .read(let raw, let origin, let settings, let generation):
                return store(raw, origin: origin, settings: settings, generation: generation)
            }
        }
        // Still changing; make sure the next tick looks again.
        withState { lastChangeCount = Self.unknownChangeCount }
        return .failed("the pasteboard kept changing while it was read")
    }

    private static let unknownChangeCount = Int.min

    private enum ReadStep {
        case done(CaptureOutcome)
        case changedDuringRead
        case read(ClipReader.Raw, ClipReader.Origin, ClipboardSettings, generation: Int)
    }

    /// The part of a check that touches the pasteboard, all under `pasteboardLock`.
    private func readPasteboard(candidates: inout [SourceApp]) -> ReadStep {
        pasteboardLock.lock()
        defer { pasteboardLock.unlock() }
        let (count, settings, generation, early): (Int, ClipboardSettings, Int, CaptureOutcome?) = withState {
            let count = pasteboard.changeCount
            if count == lastChangeCount { return (count, _settings, generation, .unchanged) }
            lastChangeCount = count
            if _paused { return (count, _settings, generation, .skippedPaused) }
            return (count, _settings, generation, nil)
        }
        if let early { return .done(early) }

        // Apps activated during a retry, and the app in front now (the only candidate when the
        // provider can't report activations).
        for app in takeRecentApps() + [apps.frontmostApp()].compactMap({ $0 }) where !candidates.contains(app) {
            candidates.append(app)
        }
        let result = ClipReader.readRaw(from: pasteboard, candidates: candidates, settings: settings)
        if pasteboard.changeCount != count { return .changedDuringRead }
        switch result {
        case .skipped(let outcome): return .done(outcome)
        case .raw(let raw, let origin): return .read(raw, origin, settings, generation: generation)
        }
    }

    /// The slow part of a check (naming the app, hashing, decoding, storing), without the
    /// pasteboard lock.
    private func store(_ raw: ClipReader.Raw, origin: ClipReader.Origin, settings: ClipboardSettings,
                       generation: Int) -> CaptureOutcome {
        let source: SourceApp
        switch origin {
        case .marker(let bundleID): source = apps.app(bundleID: bundleID)
        case .app(let app): source = app
        }
        let result = ClipReader.prepare(raw, source: source, settings: settings,
                                        existingID: { store.existingID(hash: $0) })
        do {
            switch result {
            case .skipped(let outcome):
                return outcome
            case .existing(let id, let source):
                if try store.touch(id: id, at: now(), source: source) {
                    notify(.movedToTop(id))
                    return .movedToTop(id)
                }
                // Deleted in the meantime; fall back to a fresh read next time.
                return .failed("item vanished")
            case .clip(let clip):
                // Checked under the store lock, so a clear that started after this clip was read
                // can't be undone by inserting it afterwards.
                guard let inserted = try store.insert(clip, at: now(), shouldInsert: {
                    withState { self.generation == generation }
                }) else {
                    return .failed("history was cleared while the item was being recorded")
                }
                let (id, isNew) = inserted
                notify(isNew ? .added(id) : .movedToTop(id))
                try? prune(force: false, settings: settings)
                return isNew ? .recorded(id) : .movedToTop(id)
            }
        } catch {
            return .failed(String(describing: error))
        }
    }

    // MARK: Front app tracking

    private func noteActivation(_ app: SourceApp) {
        withState {
            currentApp = app
            guard !recentApps.contains(app) else { return }
            recentApps.append(app)
            if recentApps.count > Self.recentAppsLimit { recentApps.remove(at: 1) }
        }
    }

    /// Returns the apps frontmost since the last call and starts a new list with the app in front now.
    private func takeRecentApps() -> [SourceApp] {
        withState {
            let apps = recentApps
            resetRecentApps()
            return apps
        }
    }

    /// Must be called with the state lock held.
    private func resetRecentApps() {
        recentApps = currentApp.map { [$0] } ?? []
    }

    private func poll() {
        checkNow()
        // Age limits apply even when nothing is copied; checked at most hourly, on this tick.
        let due = withState { now().timeIntervalSince(lastPrune) > 3600 }
        if due { try? prune(force: true) }
    }

    // MARK: Queries

    /// Rows matching `query`, newest first. Typically well under a millisecond for 500 items.
    public func search(_ query: ClipboardQuery = ClipboardQuery()) throws -> [ClipboardRow] {
        try store.rows(matching: query)
    }

    /// Convenience for `search(ClipboardQuery(text: text, limit: limit))`.
    public func search(_ text: String, limit: Int = 500) throws -> [ClipboardRow] {
        try store.rows(matching: ClipboardQuery(text: text, limit: limit))
    }

    /// The full item, or nil if it no longer exists.
    public func item(_ id: ClipboardItemID) throws -> ClipboardItem? {
        try store.item(id: id)
    }

    /// Number of items, pinned included.
    public func count() throws -> Int { try store.count() }

    // MARK: Editing

    public func pin(_ id: ClipboardItemID) throws { try setPinned(id, true) }
    public func unpin(_ id: ClipboardItemID) throws { try setPinned(id, false) }

    public func setPinned(_ id: ClipboardItemID, _ pinned: Bool) throws {
        guard try store.setPinned(id: id, pinned) else { throw ClipboardError.itemNotFound(id) }
        notify(.pinned(id, pinned))
        if !pinned { try? prune(force: true) }
    }

    /// Deletes one item and its image files.
    public func delete(_ id: ClipboardItemID) throws {
        guard try store.delete(id: id) else { throw ClipboardError.itemNotFound(id) }
        notify(.deleted(id))
    }

    /// Deletes all history and its image files. With `includingPinned: false`, pinned items stay.
    public func clearAll(includingPinned: Bool = true) throws {
        // Before clearing: a capture already in flight sees the change and drops its item.
        withState { generation += 1 }
        try store.clear(includingPinned: includingPinned)
        notify(.cleared)
    }

    /// Applies the count and age limits now. Happens automatically after each new item,
    /// on settings changes and hourly while monitoring.
    public func pruneNow() throws { try prune(force: true) }

    private func prune(force: Bool, settings: ClipboardSettings? = nil) throws {
        let settings = settings ?? self.settings
        let date = now()
        withState { lastPrune = date }
        let removed = try store.prune(maxItems: settings.maxItems, maxAge: settings.maxAge, now: date)
        if removed > 0 { notify(.pruned(count: removed)) }
    }

    // MARK: Restoring

    /// Puts the item back on the pasteboard and moves it to the top of history. The write is
    /// marked so it is not recorded again. Call on the main thread.
    public func copyToPasteboard(_ id: ClipboardItemID) throws {
        guard let item = try store.item(id: id) else { throw ClipboardError.itemNotFound(id) }
        // Built (including reading an image file) before taking the pasteboard lock.
        let items = try pasteboardItems(for: item.content)
        pasteboardLock.lock()
        withState {
            // Holding the state lock means a monitor tick sees the new change count as already seen.
            lastChangeCount = pasteboard.write(items: items)
        }
        pasteboardLock.unlock()
        if try store.touch(id: id, at: now()) { notify(.movedToTop(id)) }
    }

    /// Puts the item on the pasteboard, then sends ⌘V to the frontmost app.
    ///
    /// The app the user was in must already be frontmost (hide the panel and re-activate it
    /// first). Needs Accessibility permission: without it, the item is still copied and
    /// ``ClipboardError/accessibilityNotGranted`` is thrown, so the UI can say "Copied — press ⌘V".
    public func paste(_ id: ClipboardItemID) throws {
        try copyToPasteboard(id)
        guard keystrokes.canPostEvents else { throw ClipboardError.accessibilityNotGranted }
        try keystrokes.postPaste()
    }

    private func pasteboardItems(for content: ClipboardContent) throws -> [[String: Data]] {
        let marker: [String: Data] = [PasteboardTypes.ownWriteMarker: Data()]
        switch content {
        case .text(let text, let rtf):
            var item = marker
            item[PasteboardTypes.plainText] = Data(text.utf8)
            if let rtf { item[PasteboardTypes.rtf] = rtf }
            return [item]
        case .link(let link):
            var item = marker
            item[PasteboardTypes.plainText] = Data(link.utf8)
            item[PasteboardTypes.url] = Data(link.utf8)
            return [item]
        case .image(let fileURL, _, _):
            // PNG only: making a TIFF too would mean decoding and re-encoding the image on the
            // main thread. Apps that read images from the pasteboard accept PNG.
            guard let png = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                throw ClipboardError.contentMissing(fileURL.lastPathComponent)
            }
            var item = marker
            item[PasteboardTypes.png] = png
            return [item]
        case .files(let urls):
            guard !urls.isEmpty else { throw ClipboardError.contentMissing("files") }
            return urls.enumerated().map { index, url in
                var item = index == 0 ? marker : [:]
                item[PasteboardTypes.fileURL] = Data(url.absoluteString.utf8)
                return item
            }
        }
    }

    // MARK: Helpers

    private func withState<T>(_ body: () throws -> T) rethrows -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return try body()
    }

    private func notify(_ change: ClipboardChange) {
        withState { _revision += 1 }
        let post = { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self,
                                            userInfo: [Self.changeKey: change])
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}
