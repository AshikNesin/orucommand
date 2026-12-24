import Foundation

/// Identifier of a history item. Stable for the life of the item; a duplicate copy keeps the same id.
public typealias ClipboardItemID = Int64

/// What kind of thing was copied.
public enum ClipboardItemKind: Int, Sendable, CaseIterable, Codable {
    /// Plain text (rich text is kept alongside when the source offered RTF).
    case text = 0
    /// Text that is a single web or mail link.
    case link = 1
    /// A bitmap image. Stored as a PNG file beside the database, with a thumbnail.
    case image = 2
    /// One or more file URLs copied in Finder or another app.
    case file = 3
}

/// The app an item was copied from.
public struct SourceApp: Sendable, Hashable {
    public var bundleID: String?
    public var name: String?

    public init(bundleID: String?, name: String?) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// A lightweight history row for a result list. Contains no full content, so a list of
/// hundreds of rows is cheap to fetch on every keystroke.
public struct ClipboardRow: Sendable, Hashable, Identifiable {
    public let id: ClipboardItemID
    public let kind: ClipboardItemKind
    /// One line of text, whitespace collapsed, at most ``ClipboardRow/previewLength`` characters.
    /// Images read "Image 1920 × 1080"; files read "report.pdf" or "report.pdf and 2 more".
    public let preview: String
    public let sourceApp: SourceApp
    /// When the item was last copied (a duplicate copy or a paste from history updates it).
    public let copiedAt: Date
    public let isPinned: Bool
    /// Thumbnail PNG (at most 256 px on the long side) for image items, otherwise nil.
    public let thumbnailURL: URL?

    public static let previewLength = 200
}

/// The full content of a history item, for a detail view or for putting it back on the pasteboard.
public enum ClipboardContent: Sendable, Hashable {
    case text(String, rtf: Data?)
    case link(String)
    case image(fileURL: URL, pixelWidth: Int, pixelHeight: Int)
    case files([URL])
}

/// A history item with its full content.
public struct ClipboardItem: Sendable, Hashable, Identifiable {
    public let row: ClipboardRow
    public let content: ClipboardContent
    /// When the item was first copied.
    public let firstCopiedAt: Date

    public var id: ClipboardItemID { row.id }
}

/// A search over history.
public struct ClipboardQuery: Sendable, Hashable {
    /// Words to find. Each whitespace-separated word must appear somewhere in the item's
    /// content (substring match, case- and diacritic-insensitive). Empty matches everything.
    public var text: String
    /// Restrict to these kinds; nil means all kinds.
    public var kinds: Set<ClipboardItemKind>?
    /// Only pinned items.
    public var pinnedOnly: Bool
    /// Put pinned items before the others (each group newest first).
    public var pinnedFirst: Bool
    public var limit: Int

    public init(
        text: String = "",
        kinds: Set<ClipboardItemKind>? = nil,
        pinnedOnly: Bool = false,
        pinnedFirst: Bool = false,
        limit: Int = 500
    ) {
        self.text = text
        self.kinds = kinds
        self.pinnedOnly = pinnedOnly
        self.pinnedFirst = pinnedFirst
        self.limit = limit
    }
}

/// Settings the app owns and persists; pass them in at start and update them at any time.
public struct ClipboardSettings: Sendable, Equatable {
    /// Maximum number of unpinned items kept. Pinned items do not count and are never pruned.
    public var maxItems: Int
    /// Unpinned items last copied longer ago than this are removed. nil keeps them forever.
    public var maxAge: TimeInterval?
    /// Copies made while one of these apps is the source are never read or recorded.
    public var excludedBundleIDs: Set<String>
    /// How often the pasteboard's change count is checked. The timer has 50% tolerance.
    public var pollInterval: TimeInterval
    /// Text longer than this many UTF-8 bytes is not recorded.
    public var maxTextBytes: Int
    /// Images larger than this many bytes are not recorded: both the pasteboard data of
    /// compressed formats (PNG, JPEG, HEIC) and the PNG that would be stored. TIFF, which apps
    /// usually offer uncompressed, may be larger on the pasteboard (up to 4 bytes per pixel at
    /// ``maxImagePixels``), since its stored PNG is what counts.
    public var maxImageBytes: Int
    /// Images with more pixels than this (width × height) are not recorded. Checked from the
    /// image header before anything is decoded. Default 50 megapixels.
    public var maxImagePixels: Int

    public init(
        maxItems: Int = 500,
        maxAge: TimeInterval? = 30 * 24 * 60 * 60,
        excludedBundleIDs: Set<String> = ClipboardSettings.suggestedExcludedBundleIDs,
        pollInterval: TimeInterval = 0.5,
        maxTextBytes: Int = 1_000_000,
        maxImageBytes: Int = 30_000_000,
        maxImagePixels: Int = 50_000_000
    ) {
        self.maxItems = maxItems
        self.maxAge = maxAge
        self.excludedBundleIDs = excludedBundleIDs
        self.pollInterval = pollInterval
        self.maxTextBytes = maxTextBytes
        self.maxImageBytes = maxImageBytes
        self.maxImagePixels = maxImagePixels
    }

    public static let `default` = ClipboardSettings()

    /// Password managers and similar apps worth excluding by default. Most of them also mark
    /// their copies as concealed, which is honoured regardless of this list.
    public static let suggestedExcludedBundleIDs: Set<String> = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.dashlane.dashlanephonefinal",
        "com.lastpass.LastPass",
        "in.sinew.Enpass-Desktop",
        "com.nordsec.nordpass",
    ]
}

extension ClipboardSettings {
    /// Largest pasteboard data read for an image of this type. Uncompressed TIFF of an image
    /// at the pixel cap is about 4 bytes per pixel, so TIFF gets that allowance (plus 1 MB for
    /// headers); the pixel cap and the stored PNG size are the real limits.
    func rawImageByteLimit(forType type: String) -> Int {
        guard type == PasteboardTypes.tiff else { return maxImageBytes }
        let (uncompressed, overflow) = max(0, maxImagePixels).multipliedReportingOverflow(by: 4)
        let allowance = overflow || uncompressed > Int.max - 1_000_000 ? Int.max : uncompressed + 1_000_000
        return max(maxImageBytes, allowance)
    }
}

/// What happened on one check of the pasteboard. Returned by ``ClipboardHistory/checkNow()``,
/// mostly useful for tests and diagnostics.
public enum CaptureOutcome: Sendable, Equatable {
    /// The change count had not moved.
    case unchanged
    case recorded(ClipboardItemID)
    /// Already in history; moved to the top.
    case movedToTop(ClipboardItemID)
    case skippedPaused
    /// Marked concealed (a password) by the source app.
    case skippedConcealed
    /// Marked transient or auto-generated by the source app.
    case skippedTransient
    case skippedExcludedApp(String)
    /// Written by this library (copy or paste from history).
    case skippedOwnWrite
    /// No supported type, empty text, or the system refused to hand over the data.
    case skippedUnsupported
    case skippedTooLarge
    case failed(String)
}

/// Why history changed. Carried in the ``ClipboardHistory/didChangeNotification`` user info.
public enum ClipboardChange: Sendable, Equatable {
    case added(ClipboardItemID)
    case movedToTop(ClipboardItemID)
    case pinned(ClipboardItemID, Bool)
    case deleted(ClipboardItemID)
    case cleared
    case pruned(count: Int)
}

/// Errors thrown by ClipboardKit.
public enum ClipboardError: Error, Equatable, LocalizedError {
    /// Synthesising ⌘V needs Accessibility permission (System Settings › Privacy & Security ›
    /// Accessibility). The item has already been put on the pasteboard, so the user can press ⌘V.
    case accessibilityNotGranted
    case itemNotFound(ClipboardItemID)
    /// An image file went missing from the history folder.
    case contentMissing(String)
    case keyEventFailed
    case database(String)
    case storage(String)

    public var errorDescription: String? {
        switch self {
        case .accessibilityNotGranted:
            return "Pasting needs Accessibility permission. The item is on the clipboard; press ⌘V to paste it, or allow OruCommand in System Settings › Privacy & Security › Accessibility."
        case .itemNotFound(let id): return "Clipboard item \(id) no longer exists."
        case .contentMissing(let name): return "The stored file for this item is missing (\(name))."
        case .keyEventFailed: return "Could not create the ⌘V key event."
        case .database(let message): return "Clipboard database error: \(message)"
        case .storage(let message): return "Clipboard storage error: \(message)"
        }
    }
}

/// The system's per-app pasteboard access setting (macOS 15.4 and later).
public enum PasteboardAccessState: Sendable, Equatable {
    /// macOS older than 15.4, or a pasteboard without privacy controls: reads are always allowed.
    case notApplicable
    /// The app has never triggered an access alert. The next background read may show one.
    case `default`
    /// The user is asked (by a system alert) when the app reads the pasteboard programmatically.
    case ask
    case alwaysAllow
    /// Background reads return nothing. Recording cannot work until the user changes it.
    case alwaysDeny
    case unknown(Int)
}
