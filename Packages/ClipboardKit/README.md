# ClipboardKit

The clipboard-history engine for OruCommand (PRD §6.2). This is a UI-free Swift package. It
watches the general pasteboard, stores text, links, images and copied files in SQLite, searches
them fast enough to run on every keystroke, and puts items back on the pasteboard or pastes
them into the frontmost app.

- macOS 13+, Apple Silicon and Intel. No third-party dependencies.
- Uses Foundation, AppKit (pasteboard and `NSWorkspace` only), the system `SQLite3`,
  CoreGraphics and ImageIO (image decoding and thumbnails), and CommonCrypto (SHA-256 for
  de-duplication).

```
swift build                                     # library + demo
swift test                                      # unit tests (never touch the real clipboard)
swift run -c release clipboardkit-demo bench    # search timings
```

## Quick start

```swift
import ClipboardKit

let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("OruCommand/Clipboard", isDirectory: true)

var settings = ClipboardSettings()          // 500 items, 30 days, password managers excluded
settings.excludedBundleIDs.insert("com.example.secret-app")
let history = try ClipboardHistory(directory: folder, settings: settings)
history.startMonitoring()

// Per keystroke in the panel:
let rows = try history.search(ClipboardQuery(text: searchField.stringValue, pinnedFirst: true))

// ↩  paste into the app the user was in (re-activate it first, see "Pasting")
do { try history.paste(row.id) }
catch ClipboardError.accessibilityNotGranted { showFooter("Copied. Press ⌘V to paste.") }

// ⌘↩ copy only, ⌘P pin, ⌘⌫ delete
try history.copyToPasteboard(row.id)
try history.pin(row.id)            // unpin(_:), setPinned(_:_:)
try history.delete(row.id)

// Commands
try history.clearAll()             // "Clear history"
history.pause(); history.resume()  // "Pause" / "Resume"

// Refresh the list when history changes
NotificationCenter.default.addObserver(forName: ClipboardHistory.didChangeNotification,
                                       object: history, queue: .main) { _ in reload() }
```

## Types

| Type | What it is |
| --- | --- |
| `ClipboardHistory` | The engine. Create one per app with a folder you own. |
| `ClipboardSettings` | `maxItems` (500), `maxAge` (30 days, `nil` = keep), `excludedBundleIDs` (defaults to `suggestedExcludedBundleIDs`), `pollInterval` (0.5 s), `maxTextBytes` (1 MB), `maxImageBytes` (30 MB), `maxImagePixels` (50 MP). Assign `history.settings` at any time; limits are applied straight away. |
| `ClipboardQuery` | `text` (words, all must match), `kinds`, `pinnedOnly`, `pinnedFirst`, `limit`. |
| `ClipboardRow` | A lightweight list row: `id`, `kind`, `preview` (one line, ≤ 200 chars), `sourceApp` (`bundleID`, `name`), `copiedAt`, `isPinned`, `thumbnailURL` (images only, ≤ 256 px PNG). |
| `ClipboardItem` | `row` plus full `content` and `firstCopiedAt`, from `history.item(id)`. |
| `ClipboardContent` | `.text(String, rtf: Data?)`, `.link(String)`, `.image(fileURL:pixelWidth:pixelHeight:)`, `.files([URL])`. |
| `ClipboardItemKind` | `.text`, `.link`, `.image`, `.file`. |
| `ClipboardChange` | In the notification's `userInfo[ClipboardHistory.changeKey]`: `.added`, `.movedToTop`, `.pinned`, `.deleted`, `.cleared`, `.pruned(count:)`. |
| `ClipboardError` | `.accessibilityNotGranted`, `.itemNotFound`, `.contentMissing`, `.keyEventFailed`, `.database`, `.storage`. Each has a user-readable `errorDescription`. |
| `CaptureOutcome` | Result of `checkNow()`, for tests and diagnostics: recorded, moved to top, or why something was skipped. |
| `AccessibilityPermission` | `isGranted`, `request()`, `settingsURL`. |
| `PasteboardAccessState`, `PasteboardPrivacy` | The macOS 15.4+ pasteboard privacy setting, and the System Settings link for it. |
| `PasteboardSource`, `SourceAppProvider`, `KeystrokePoster` | Protocols you can implement to inject a fake pasteboard, front-app lookup and ⌘V poster. The defaults are `SystemPasteboard`, `WorkspaceSourceAppProvider` and `SystemKeystrokePoster`. `SourceAppProvider.observeActivations(_:)` reports app switches; it has a default implementation returning nil (no tracking), so existing conformers still compile. |

## Monitoring

- `startMonitoring()` starts a `DispatchSourceTimer` on a private utility-QoS queue. It fires
  every `pollInterval` with 50% leeway, so the system can coalesce wake-ups. Each tick reads
  `changeCount` and returns at once if it hasn't changed. Content is read only after a change,
  and only once the type-only checks below have passed. Whatever was already on the pasteboard
  at start is not recorded.
- `stopMonitoring()` cancels the timer. `pause()` keeps the timer running but reads nothing, and
  copies made while paused are not recorded after `resume()`. Pause state lives in memory only,
  so the app persists it.
- Age limits apply when items are added, when settings change, when an item is unpinned, and
  hourly on a timer tick. No extra timer is used.
- `checkNow()` runs one check on the calling thread and returns a `CaptureOutcome`.
- **Changes during a read**: after reading content, the change count is compared with the one
  the check started from. If another app wrote in between, everything read is discarded and the
  new item is checked from the start (up to three tries in one check; after that the check
  returns `.failed` and the next tick tries again). So content is never stored under the type
  checks of a different item.

### What gets recorded

The checks run in this order:

1. **Our own writes**: items carrying `app.orucommand.clipboardkit.own-write`, or whose change
   count ClipboardKit wrote itself. These are skipped.
2. **Secrets**: `org.nspasteboard.ConcealedType`, plus the legacy `com.agilebits.onepassword`,
   `com.typeit4me.clipping`, `Pasteboard generator type` and `net.antelle.keeweb`. These are skipped
   without reading their content.
3. **Transient**: `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType` and
   `de.petermaurer.TransientPasteboardType`. These are skipped without reading their content.
4. **Excluded apps**: if the copy carries an `org.nspasteboard.source` marker, that app is the
   source. Otherwise the copy may have been made in any app that was frontmost since the
   previous check (up to ~0.75 s), because the user may have switched apps before the tick.
   ClipboardKit tracks app activations (`NSWorkspace.didActivateApplicationNotification`,
   through `SourceAppProvider.observeActivations`) and skips the copy if **any** of those apps
   is in `excludedBundleIDs`, without reading its content. A recorded copy is attributed to the
   earliest of them, the app that was in front when the change most plausibly happened. A
   provider that doesn't track activations falls back to the app in front at check time.
5. **Content**, by priority:
   - File URLs become a `.file` item.
   - Otherwise, plain text becomes `.link` if it is a single http(s), ftp or mailto URL, else
     `.text`. RTF is kept beside it if offered.
   - Otherwise PNG, TIFF, JPEG or HEIC becomes an `.image` item, stored as PNG with a 256 px
     thumbnail made once.
   - Size limits: text over `maxTextBytes` is rejected before anything else is done with it.
     Images over `maxImagePixels` (width × height, read from the header before decoding) are
     rejected, and so are images whose stored PNG would exceed `maxImageBytes`. The pasteboard
     data of PNG, JPEG and HEIC may be at most `maxImageBytes`; TIFF, which apps usually offer
     uncompressed, may be up to 4 bytes per pixel at the pixel cap (~201 MB with the defaults),
     so an ordinary 12 MP TIFF copy (~48 MB) is accepted.
   - Empty text and unknown types are ignored.

**De-duplication**: each item has a SHA-256 of its content (text, the file paths, or the image
bytes). Copying something already in history updates its time and source app and moves it to
the top, keeping its id and pin. Images are hashed before any decoding, so re-copying an image
never re-encodes it or regenerates its thumbnail.

## Querying

`search(_:)` is a single SQLite query using `instr()` per word on a stored, case-, diacritic-
and width-folded copy of the content. Matching is substring-based, so "sw" finds "Swift". Rows
come back newest first, optionally with pinned items first. The first **8 KB of characters** of
each item are searchable; this bounds worst-case search time. The full text is still stored and
pasted. The row columns come before the large text columns, so listing never reads big rows.

## Pasting

- `copyToPasteboard(id)` writes the item with the own-write marker, records the new change count
  so it is never recorded again, and moves the item to the top.
- `copyToPasteboard` writes images as PNG only. (Earlier versions also made a TIFF, which meant
  decoding and re-encoding the image on the main thread.)
- `paste(id)` copies the item, then posts ⌘V through the HID event tap. The key code is the one
  that types "v" with ⌘ held in the current ASCII-capable keyboard layout
  (`TISCopyCurrentASCIICapableKeyboardLayoutInputSource` + `UCKeyTranslate`), so it is right on
  Dvorak, AZERTY and "Dvorak – QWERTY ⌘". It falls back to key code 9 (V on ANSI) if the layout
  can't be read, and when called off the main thread it reuses the last code found. **The target app must already be frontmost.** The shell should hide the panel,
  re-activate the app that was in front before (`NSRunningApplication.activate`), and call
  `paste` once it is active (after `NSWorkspace.didActivateApplicationNotification`, or after
  about 50 ms).
- Pasting needs **Accessibility** permission. `history.canPaste` or
  `AccessibilityPermission.isGranted` (`CGPreflightPostEventAccess`) checks it without showing
  any UI. `AccessibilityPermission.request()` shows the system prompt. Without permission,
  `paste` still copies the item and then throws `ClipboardError.accessibilityNotGranted`, so the
  UI can say "Copied. Press ⌘V".

## Threading rules

- Every public method is thread-safe and may be called from any thread.
- Queries (`search`, `item`, `count`) are synchronous and take well under a millisecond for a
  typical 500-item history, so call them on the main thread per keystroke. They hold the store
  lock only for one SQL statement. Image encoding and image file writes happen outside the
  lock (files are written to a temporary name and renamed), so a capture never blocks a search
  for long.
- The pasteboard is never used from two threads at once: a monitor check holds a pasteboard
  lock for all its reads (types, marker, content), and `copyToPasteboard` holds it for the
  write. Neither holds it across disk or decoding work.
- `clearAll()` can't be undone by a capture in flight: a capture read before the clear is
  dropped (its image files removed) instead of being inserted after it.
- `copyToPasteboard` and `paste` write to the pasteboard on the calling thread; **call them on
  the main thread**.
- Monitoring runs on ClipboardKit's own background queue.
- `didChangeNotification` is always posted on the **main thread**. `revision` increments on every
  change.

## Storage and privacy

- Everything lives in the folder you pass in: `clipboard.sqlite` (plus its `-wal`/`-shm` files)
  and an `images/` folder.
- The folder and `images/` are created as `0700`, and the database and image files as `0600`.
- `PRAGMA secure_delete` is on, and the write-ahead log is truncated after deletions, so deleted
  clips don't linger on disk. `clearAll()` also deletes every image file and runs `VACUUM`.
- Image files that are no longer referenced are removed on open. Image files of deleted or
  pruned items are removed only after the deletion has committed, so a failed commit (disk
  full) never leaves rows without their files.
- If `clipboard.sqlite` is damaged (`SQLITE_NOTADB` / `SQLITE_CORRUPT` on open), it and its
  `-wal`/`-shm` files are deleted and an empty history is created, rather than failing on
  every launch. (Deleted, not moved aside, since the content can't be read and should not
  linger.)
- The schema version is kept in `PRAGMA user_version`. An empty file (0) is set up as version 1;
  version 1 is opened as is; a higher version (written by a newer OruCommand) makes `init`
  throw `ClipboardError.database` and the file is left untouched.
- No network access, no logging of content.

## Pasteboard privacy on macOS 15.4+ (PRD §11 risk)

Findings on this Mac (macOS 27.2.1, build 26B131):

- Since macOS 15.4, each app has an `NSPasteboard.accessBehavior`: `default`, `ask`,
  `alwaysAllow` or `alwaysDeny`. The SDK header says the general pasteboard **asks on
  programmatic access** by default. A background read (`string(forType:)`, `data(forType:)`,
  `readObjects`) by an app that hasn't been allowed shows a system alert. After the first alert
  the app appears in **System Settings › Privacy & Security › Paste from Other Apps** with Ask,
  Always Allow or Always Deny. Reads the user starts by pasting (⌘V, Edit › Paste) are always
  allowed without an alert.
- The privacy pane exists on this macOS version, with the anchor `Privacy_Pasteboard` (opened by
  `PasteboardPrivacy.settingsURL`). Its own text says a change takes effect **only after the app
  quits**: "“%@” will be able to access pasteboard contents from other applications until it is
  quit."
- Reading `changeCount` and `types` reads no content and needs no permission. ClipboardKit polls
  only `changeCount`, and reads types before content, so excluded and concealed copies never
  cause a content read.
- `detectedPatterns` / `detectedValues` / `detectedMetadata` (15.4+) report whether the first
  item *looks like* a URL, number and so on, without an alert. They **don't** return the content,
  so they cannot replace reading for a clipboard history. At most they could gate reads. They
  don't help here.
- Access is decided for the *responsible* app. The demo, run from a terminal-like host that the
  user had already set to Always Allow, reported `alwaysAllow`, and its reads succeeded silently.
  Run inside a Seatbelt sandbox that blocks the pasteboard service, it saw `changeCount` 0, no
  types, and `default`.

**What the app should do in onboarding**

1. On first run of the clipboard feature, read `history.pasteboardAccess`.
2. If it is `.default` or `.ask`, explain first that macOS will ask whether OruCommand may read
   the clipboard from other apps, and that **Always Allow** in Paste from Other Apps is needed for
   history to work in the background. Then let the first capture trigger the alert, or offer a
   button that opens `PasteboardPrivacy.settingsURL`.
3. If it is `.alwaysDeny`, recording can't work. Show a persistent notice with the settings
   link, and note that the change applies after OruCommand restarts. Searching and pasting
   existing history still work.
4. If it is `.alwaysAllow` or `.notApplicable` (macOS 13–15.3), nothing is needed.

Don't read the pasteboard at launch: ClipboardKit doesn't record what's already there, so the
first read, and any alert, happens only after the user copies something.

## Demo

`clipboardkit-demo` writes only to a fresh temporary folder that it deletes on exit (including
Ctrl-C), and never prints clipboard contents.

| Command | What it does |
| --- | --- |
| `selftest` | End-to-end check through `NSPasteboard` on a private uniquely named pasteboard (your clipboard is untouched). |
| `monitor [seconds]` | Watches the real general pasteboard and reports kinds, sizes and source apps. |
| `privacy` | Prints the access state, tries `detectedPatterns` and one read (length only). |
| `bench [items] [--long]` | Search timings over synthetic history. `--long` makes every item about 40 KB. |
| `idle-cpu [seconds]` | CPU used while monitoring with nothing copied. |

Measured on an Apple Silicon Mac, macOS 27.2.1, release build:

| Measure | Result |
| --- | --- |
| Search, 500 typical items (800 queries) | median 0.25–0.27 ms, p95 0.31–0.33 ms, max 0.39–0.64 ms |
| Search, 500 items of ~40 KB each (worst case) | median 2.2 ms, p95 2.7 ms, p99 2.9 ms |
| Recording a text item (incl. de-dup and pruning) | ~0.23 ms |
| Idle CPU, 0.5 s poll, 60 s | 0.04% of one core (~25 ms CPU per minute, demo run loop included) |

## Not done here

- The paste key lookup is tested against the installed US, Dvorak and "Dvorak – QWERTY ⌘"
  layout data, but no keystroke was posted on a real non-ANSI layout.
- Only the first pasteboard item's text, RTF and image representations are kept. HTML and other
  custom types are not restored.
- Images copied from different apps that encode the same picture differently are not
  de-duplicated against each other.
