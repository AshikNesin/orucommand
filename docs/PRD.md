# PRD: OruCommand, a minimal launcher for macOS

**OruCommand**: "Oru" is Tamil for "one", so one command for everything. A sibling to OruKey and
OruBar. Status: draft for review, 24 Dec 2026.

## 1. Summary

One keyboard-driven panel that does four things well: launch apps, recall the clipboard, insert
emoji and arrange windows. Native, tiny, private and free. It's a faster, lighter take on
Spotlight and Raycast, starting with four features and room to add more later.

## 2. Who it's for

Any Mac user who wants one fast keyboard panel in place of Spotlight, a clipboard manager, the
emoji picker and a window tool. That includes people who use Raycast for only a handful of its
features. First user: you.

## 3. Principles

1. **Speed is the feature.** The panel must feel instant, every time, including right after login.
2. **Keyboard first.** Every action works without the mouse.
3. **Four features, done properly.** No extensions, no store, no AI, no accounts.
4. **Private by default.** No network access at all. Nothing leaves the Mac.
5. **Looks native.** System materials, fonts and icons, light and dark, no custom chrome.

## 4. Performance budgets

These are release gates, measured on an M1 Air and checked by a script before every release.

| Measure | Budget |
| --- | --- |
| Hotkey press to panel on screen | under 50 ms |
| Keystroke to updated results | under 16 ms (one frame) |
| Memory while idle in the background | under 40 MB |
| CPU while idle | 0%, no timers faster than the clipboard check |
| App size on disk | under 5 MB |
| Launch at login to ready | under 300 ms |

How: the panel is created once and kept hidden; the app list is indexed in memory and refreshed
when the Applications folders change; results are drawn by an AppKit table, not SwiftUI lists;
app icons are loaded lazily and cached.

## 5. The panel

- One floating panel, centred slightly above the middle of the active screen.
- Opens with a global hotkey, default `⌥Space`. `Esc` or clicking away closes it.
- **Every keyboard shortcut can be changed in Settings:** the global hotkeys and the shortcuts
  inside the panel (second action, pin, delete, pick a row). The keys below are the defaults.
  Settings warns when two shortcuts clash and has a "Reset to defaults" button.
- A search field on top, a result list below, and a one-line footer showing what `↩` will do.
- `↑` `↓` move, `↩` runs the main action, `⌘↩` runs the second action, `⌘1`–`⌘9` pick a row.
- Typing a keyword and `Tab` or `Space` enters a mode: `clip`, `emoji`, `win`. Each mode also has
  its own optional global hotkey, so the clipboard can open straight away.
- Always opens empty and ready to type. It never restores the previous search.

## 6. Features

### 6.1 App launcher

- Finds apps in `/Applications`, `/System/Applications`, `~/Applications` and their subfolders,
  plus System Settings panes.
- Fuzzy matching on names and initials ("vsc" finds Visual Studio Code).
- Ranking learns: the apps you pick most, and most recently, for a given query come first.
- `↩` opens or switches to the app. `⌘↩` shows it in Finder.
- The app's own commands (Clipboard History, Emoji, each window action, Settings, Quit) appear
  in the same results.
- Empty state: your most used apps.

### 6.2 Clipboard history

- Keeps text, links, images and copied files. Default limit: 500 items or 30 days, changeable.
- Search by content. Each row shows a preview, the source app and when it was copied.
- `↩` pastes into the app you were in. `⌘↩` copies without pasting. `⌘P` pins, `⌘⌫` deletes.
- Skips anything password managers mark as secret, and any app on an exclude list.
- Stored only on this Mac, in the app's own folder, readable only by you. A "Clear history"
  command wipes it. A "Pause" command stops recording.

### 6.3 Emoji search

- Search by name and keyword ("thumbs", "party", "flag india").
- `↩` pastes into the app you were in. `⌘↩` copies.
- Remembers recent emoji and a default skin tone.
- Grid layout, since emoji are scanned by eye faster in a grid than a list.
- The emoji data is bundled at build time from the Unicode data files, so no network is needed.

### 6.4 Window management

- Actions: left and right half, top and bottom half, four quarters, thirds, maximise, centre,
  restore to the previous size, and move to the next or previous display.
- Each action is a command in the panel and can have its own global hotkey. Suggested defaults
  use the Hyper key from OruKey: Hyper + arrows for halves, Hyper + `↩` to maximise.
- Acts on the window that was in front before the panel opened.
- Pressing the same half twice cycles through half, two thirds and one third.

## 7. Settings

A small standard settings window: a Shortcuts tab listing every shortcut with a recorder,
launch at login, clipboard limits and excluded
apps, emoji skin tone, and a permissions panel that shows what is granted and why it's needed.
No menu bar icon by default; it can be turned on.

## 8. Permissions

| Permission | Needed for | If refused |
| --- | --- | --- |
| Accessibility | Moving windows; pasting into the front app | Those actions explain what's missing; launching, searching and copying still work |

Nothing else. No Full Disk Access, no network, no contacts or calendars.

## 9. Not in version 1

Extensions or a plugin API, AI, file search, calculator and conversions, snippets and text
expansion, notes, window drag-to-snap, cloud sync, in-app updates, and Windows or Linux.
Calculator and file search are the likeliest additions for a version 2.

## 10. Technical approach

- **Swift, AppKit for the panel, SwiftUI only for Settings.** No third-party dependencies.
- **macOS 13 or later**, Apple Silicon and Intel.
- **Build:** Swift Package plus a Makefile, like OruKey, so it builds with the Command Line Tools.
- **Storage:** SQLite (ships with macOS) for clipboard history and ranking; images as files.
- **Global hotkeys:** the Carbon hotkey API, which needs no permission.
- **Distribution:** signed with the existing Developer ID, notarized, released on GitHub and
  through the existing Homebrew tap. MIT licence.
- **Tinycast is inspiration only.** It is AGPL-3.0, so none of its code is copied or adapted.

## 11. Risks

- **Clipboard privacy prompts.** Recent macOS versions can alert the user when an app reads the
  clipboard in the background. This needs testing on macOS 26 first, since it shapes the
  clipboard feature's onboarding.
- **`⌘Space` belongs to Spotlight.** Using it means the user turning Spotlight's shortcut off by
  hand, so the default is `⌥Space`.
- **Window actions vary by app.** Some apps resist resizing. A test list of awkward apps
  (Terminal, Xcode, Electron apps, System Settings) is part of the release check.
- **Scope creep.** Each of the four features has an obvious "one more thing". Section 9 is the answer.

## 12. Milestones

1. **Panel and launcher.** Hotkey, panel, app index, ranking. Usable daily from here.
2. **Clipboard history.**
3. **Emoji search.**
4. **Window management.**
5. **Polish and release.** Settings, onboarding, icon, budgets script, README, 1.0 on Homebrew.

Each milestone ends with the performance budgets passing.

## 13. Success

- You use it in place of Spotlight and Raycast for a month without going back.
- All six performance budgets pass on every release.
- A new user is launching apps within 30 seconds of installing, with no setup.

## 14. Open questions

1. ~~Name~~: decided, OruCommand.
2. ~~Minimum macOS~~: decided, 13.
3. ~~Default hotkey~~: decided, `⌥Space`, with every shortcut changeable.
4. **Calculator.** Out of version 1 unless you say otherwise.
5. ~~OruBar~~: decided, a separate app. OruCommand doesn't depend on it.
