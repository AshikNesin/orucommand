# WindowKit

Window management for OruCommand (PRD §6.4): halves, quarters, thirds, maximise, centre, restore,
and moving windows between displays. It's a standalone Swift package with no UI and no dependencies.
It uses the public Accessibility API and needs macOS 13 or later (Apple Silicon and Intel).

```
Packages/WindowKit
├── Sources/WindowKit/
│   ├── WindowAction.swift         action list: ids, names, keywords, default shortcuts
│   ├── WindowShortcut.swift       key + modifiers, Carbon key codes and flags
│   ├── WindowError.swift          typed errors with user-facing messages
│   ├── WindowManager.swift        public entry point: applies actions to real windows
│   ├── HistoryStore.swift         per-window restore/cycle state, least-recently-used
│   ├── Geometry/                  pure: no AX, no AppKit, fully unit-tested
│   │   ├── ScreenInfo.swift       displays + AppKit ⇄ Accessibility coordinate flip
│   │   └── WindowLayout.swift     (action, frame, screens, history) → target frame
│   └── Accessibility/AXWindow.swift   thin AXUIElement wrapper
├── Sources/windowkit-demo/        command-line demo
└── Tests/WindowKitTests/          Swift Testing suites (geometry and state)
```

## Using it from the app

```swift
import WindowKit

let windows = WindowManager()          // keep one for the app's lifetime (it holds restore/cycle state)

// 1. Show the commands and register default hotkeys.
for item in WindowAction.catalogue {
    item.id                            // "left-half": stable, use for settings keys and command ids
    item.displayName                   // "Left Half"
    item.keywords                      // ["window", "half", "snap", "tile"]: extra search terms
    item.defaultShortcut.keyCode       // Carbon virtual key code (kVK_LeftArrow)
    item.defaultShortcut.carbonModifiers  // cmdKey|shiftKey|optionKey|controlKey for RegisterEventHotKey
    item.defaultShortcut.description   // "⌃⌥⇧⌘←"
}

// 2. Before opening the panel, remember the app that was in front.
let targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

// 3. Run an action (main thread). From a global hotkey, pass nil: the focused window is used.
do {
    let result = try windows.perform(.leftHalf, pid: targetPID)
    print(result.finalFrame, result.duration)
} catch let error as WindowError {
    showMessage(error.localizedDescription)   // short, ready to show
}
```

Run actions from the panel after it has closed, or at least after it has stopped being key, so the
target app's window is the one that gets moved. Passing the pid makes this robust either way.

### API

| Symbol | What it is |
| --- | --- |
| `WindowAction` | `enum`, `CaseIterable`, `Codable`. `id` / `init?(id:)`, `displayName`, `keywords`, `defaultShortcut`, `cycles`, `resizes`. |
| `WindowAction.catalogue` | `[WindowActionDescriptor]` in display order: the one list the app shows and binds. |
| `WindowShortcut` | `key` (`Key`, with `keyCode` and `symbol`), `modifiers` (`OptionSet`, `.hyper`, `carbonFlags`), `description`. `Codable`, so it can be saved. |
| `WindowManager` | `@MainActor`. `perform(_:pid:) throws -> WindowActionResult`, `setFrame(_:pid:)`, `focusedWindowFrame(pid:)`, `clearHistory()`, `static isTrusted(prompt:)`, `static accessibilitySettingsURL`, `static currentScreens()`. |
| `WindowActionResult` | `previousFrame`, `targetFrame`, `finalFrame`, `screenID`, `duration`. |
| `WindowError` | `notTrusted`, `noWindow`, `notResizable`, `fullScreen`, `minimized`, `noOtherDisplay`, `nothingToRestore`, `noScreens`, `accessibility(operation:code:)`. All have an `errorDescription`. |
| `WindowLayout` | The pure geometry: `plan(_:windowFrame:screens:history:)`, `tile(_:step:in:)`, `anchored(size:to:anchor:within:)`, `centered(size:in:)`, `mapFreely(_:from:to:)`, `screen(for:in:)`, `orderedScreens(_:)`. |
| `ScreenInfo`, `CoordinateSpace` | Displays in Accessibility coordinates, and the AppKit ⇄ Accessibility flip. |
| `WindowHistory`, `LayoutPlan`, `Anchor` | The state and plan values passed through `WindowLayout`. `LayoutPlan.keepsOnScreen` says whether the window may be nudged onto the visible frame after an app rounds its size (false for restore). |

### Permission

`WindowManager.isTrusted()` checks Accessibility trust without side effects. `isTrusted(prompt: true)`
also shows the system alert that offers to open System Settings. `accessibilitySettingsURL` opens the
right pane directly. Every action checks trust first and throws `WindowError.notTrusted`.
Trust belongs to the signed app bundle, so a debug build or a re-signed build may need re-granting.

## Actions and default shortcuts

All defaults use Hyper (`⌃⌥⇧⌘`, as produced by OruKey).

| id | Name | Default |
| --- | --- | --- |
| `left-half` | Left Half | Hyper `←` |
| `right-half` | Right Half | Hyper `→` |
| `top-half` | Top Half | Hyper `↑` |
| `bottom-half` | Bottom Half | Hyper `↓` |
| `top-left-quarter` | Top Left Quarter | Hyper `U` |
| `top-right-quarter` | Top Right Quarter | Hyper `I` |
| `bottom-left-quarter` | Bottom Left Quarter | Hyper `J` |
| `bottom-right-quarter` | Bottom Right Quarter | Hyper `K` |
| `first-third` | Left Third | Hyper `D` |
| `center-third` | Centre Third | Hyper `F` |
| `last-third` | Right Third | Hyper `G` |
| `first-two-thirds` | Left Two Thirds | Hyper `E` |
| `last-two-thirds` | Right Two Thirds | Hyper `T` |
| `maximize` | Maximise | Hyper `↩` |
| `center` | Centre | Hyper `C` |
| `restore` | Restore | Hyper `⌫` |
| `next-display` | Move to Next Display | Hyper `]` |
| `previous-display` | Move to Previous Display | Hyper `[` |

The quarters follow the shape of the `U I / J K` block, and the thirds sit on the home row (`D F G`) with
`E` and `T` above them for two-thirds. Letter keys are Carbon key codes, so they refer to key positions
(ANSI layout), not the characters printed on the keys. Hyper + letter is popular for launching apps
with OruKey, so the settings clash warning matters here.

## Behaviour

- **Visible frame.** Layouts use each display's visible frame, which leaves out the menu bar and the
  Dock wherever it is (bottom, left or right, or hidden).
- **Which display.** A window belongs to the display that shows the largest part of it. A window that
  is entirely off-screen goes to the nearest display.
- **Rounding.** Tile edges are rounded to whole points one by one, so neighbouring tiles always meet
  exactly, with no gap or overlap, even on odd sizes.
- **Cycling.** Pressing the same half action again goes ½ → ⅔ → ⅓ → ½, from the same edge. Any
  other action, or moving the window by hand, starts again at ½.
- **Thirds** run left to right. On a portrait display (taller than it is wide) they run top to bottom.
- **Centre** keeps the size. If the window is taller than the screen, its title bar stays below the
  menu bar.
- **Restore** goes back to the frame from before the first action of the current sequence. A sequence
  is any run of WindowKit actions that the user hasn't interrupted by moving the window by hand. Restore
  works only while the window is still where the last action left it (within the same 2 pt tolerance
  used for cycling, and allowing for apps that round their size); once the user has moved or resized
  it by hand, the sequence is over and restore throws `nothingToRestore`. It also throws that with no
  history, or when pressed twice. Restore works across display moves and puts the window back exactly,
  even if the saved frame spans two displays or is bigger than the visible frame: it is never nudged
  back onto the screen (`LayoutPlan.keepsOnScreen` is false). If the original display has gone, the
  window comes back centred on the current display at its old size.
- **Next/previous display** orders displays left to right, then top to bottom, and wraps around.
  A tiled window is tiled the same way on the other display, keeping its cycle position. Any other
  window keeps its size (it shrinks only if it doesn't fit) and its relative place in the free space,
  so a centred window stays centred and a window against the left edge stays there.
- **No animation.** Frames are set directly. The call returns when the window is in place.
- **Full screen** windows (macOS full screen, `AXFullScreen`) are left alone: `fullScreen`.
  Minimised windows give `minimized`.
- **Fixed-size windows** give `notResizable` for actions that resize. Centre and display moves still
  work if the window fits.

## How a frame is applied

`WindowManager` keeps the side effects thin. For each action:

1. Find the window: the app's `AXFocusedWindow`, then `AXMainWindow`, then its first standard
   window that isn't minimised. Without a pid it uses the system-wide focused app, falling back to
   `NSWorkspace.frontmostApplication`. A pid whose app has quit gives `noWindow` at once, without
   any AX call.
   **Timeouts.** On first use WindowKit sets the process-wide AX messaging timeout to 1 s (on the
   system-wide element, which Apple documents as applying to every element without its own
   timeout), and sets 1 s on every element it uses as well. Note that the process-wide timeout also
   applies to the app's other Accessibility calls. A timeout ends the action straight away with
   `accessibility(operation:code:)` ("The app didn't respond to …", code -25204), so a hung app
   costs about 1 s, not one timeout per call. 1 s rather than less because heavy windows can take a
   few hundred milliseconds to lay out after a resize, and those apps are slow, not hung.
2. Plan with `WindowLayout.plan` (pure).
3. If the app has `AXEnhancedUserInterface` on, turn it off and put it back afterwards. When it is
   on (VoiceOver and some assistive apps set it), apps animate AX frame changes, which makes the
   steps below slow and inaccurate. It is put back on every exit path, including errors. After a
   timeout the "back on" message is sent from a background queue: messages that time out are still
   delivered in order once the app recovers, so the setting ends up back on without the caller
   waiting a second timeout.
4. Set the **size**, then the **position**, then the **size again** only if the app didn't take it.
   The first size makes a window small enough before it moves to a smaller display. The second fixes
   apps that limit size to the display the window was on.
5. Read the frame back. If the app rounded the size (terminals snap to character cells) or enforced a
   minimum size, move it again so it keeps the intended edge: a right half stays flush right, a
   bottom-right quarter keeps its corner, and a centre third stays centred. The window is kept on the
   visible frame wherever it fits, except after restore, which only corrects drift from the saved
   origin.
6. Record the frame the window really ended up with. That way, cycling and restore still recognise
   the window when the app rounded its size.

History is kept per window (an `AXUIElement` compared with `CFEqual`) for the 64 most recently used
windows: each action moves its window to the front, and the least recently used one is dropped.

### Coordinates

The Accessibility API uses a space with its origin at the **top-left of the primary display**, with y
going down. AppKit (`NSScreen`) puts the origin at the **bottom-left of the primary display**, with y
going up. `CoordinateSpace.flip` converts between them using the primary display's height. Displays
to the left of or above the primary one have negative coordinates in both spaces. All of
`WindowLayout` works in Accessibility coordinates.

## Demo

```sh
swift run windowkit-demo list                     # actions and shortcuts
swift run windowkit-demo trust                    # is this process trusted?
swift run windowkit-demo screens                  # displays (Accessibility coordinates)
swift run windowkit-demo frame --pid 1234         # a window's frame
swift run windowkit-demo left-half left-half --pid 1234   # apply actions in turn (shows cycling)
swift run windowkit-demo set-frame 100 100 800 600 --pid 1234   # put a window back
swift run windowkit-demo bench maximize 20 --pid 1234           # time an action end to end
swift run windowkit-demo bench-geometry           # time the pure layout step
```

Without `--pid`, the demo acts on the focused window. When you run it from a terminal, that's the
terminal's own window. The process that needs Accessibility trust is the terminal app.

## Tests

```sh
swift test
```

There are 59 tests in 10 suites, covering:

- every action on one display;
- the Dock on the bottom, left and right, and hidden;
- displays to the left, above and to the right, with different sizes and negative origins;
- a portrait display;
- choosing the display and its order;
- coordinate flips;
- cycling, including apps that round sizes;
- restore, including across displays, frames that span displays, a display that has gone, and
  ending the sequence when the window is moved by hand;
- least-recently-used eviction of window history;
- moving tiled and free windows between displays of different sizes;
- anchoring when apps round or clamp sizes;
- the catalogue's ids and shortcuts.

If the build fails inside a restricted sandbox (`sandbox-exec: Operation not permitted`), add
`--disable-sandbox` to `swift build` and `swift test`. If the sandbox also forbids writing to
`.build`, run them outside it.

The Accessibility layer (`AXWindow`, `WindowManager`'s apply step) has no unit tests: it needs a
trusted process and real windows. Check it by hand with `windowkit-demo`.
