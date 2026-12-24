# OruCommand

One keyboard panel for macOS that **launches apps**, recalls the **clipboard**, inserts **emoji**
and **arranges windows**. Native, tiny, private and free.

Press `⌥Space`, type a few letters and press Return. "Oru" is Tamil for "one": one command for
everything. A sibling to [OruKey](https://github.com/AshikNesin/orukey) and
[OruBar](https://github.com/AshikNesin/orubar).

## Install

```sh
brew install --cask AshikNesin/tap/orucommand
```

Or download the zip from [Releases](https://github.com/AshikNesin/orucommand/releases/latest) and
move `OruCommand.app` to Applications. Requires macOS 13 or later, Apple Silicon or Intel.

## Set up

1. Open **OruCommand** from Applications. The panel appears; from then on `⌥Space` opens it.
2. Type `settings` and press Return, then open **Permissions** and allow **Accessibility**. It is
   needed for two things only: moving windows, and pasting into the app you were in. Launching,
   searching and copying work without it.
3. In **General**, turn on **Launch at login**.

OruCommand has no Dock icon and no menu bar icon (you can turn one on in Settings).

### On a Mac where you can't allow Accessibility

On a managed work laptop you may not be allowed to turn Accessibility on. In Settings → General,
set **This Mac** to **Limited access**. OruCommand then never asks for it: `↩` copies a clipboard
item or emoji instead of pasting it (press `⌘V` yourself), and window management is hidden along
with its shortcuts. Launching, clipboard history and emoji search work the same.

## What it does

| Type | To |
| --- | --- |
| a few letters of a name | Open an app or a System Settings pane. `vsc` finds Visual Studio Code, and the apps you pick most come first. |
| `clip` then `Tab` | Search what you copied: text, links, images and files. `↩` pastes, `⌘↩` copies, `⌘P` pins, `⌘⌫` deletes. |
| `emoji` then `Tab` | Search emoji by name or keyword (`thumbs`, `party`, `flag india`). `↩` pastes, `⌘↩` copies. |
| `win` then `Tab` | Move the window you were in: halves, quarters, thirds, maximise, centre, restore, next display. |

In any list, `↑` `↓` move, `↩` runs the row, `⌘↩` runs its second action and `⌘1`–`⌘9` pick a row.
`Esc` closes the panel.

**Every shortcut can be changed** in Settings → Shortcuts, which warns when two clash. Each mode and
each window action can have its own global shortcut. Halves and maximise start on Hyper
(`⌃⌥⇧⌘`) + arrows and `↩`, which pair with OruKey.

## Privacy

- **No network access at all.** Nothing leaves your Mac, and there is no telemetry.
- Clipboard history is stored only in `~/Library/Application Support/OruCommand`, readable only by
  you. It skips anything password managers mark as secret and any app on the exclude list
  (Settings → Clipboard). **Clear Clipboard History** wipes it and **Pause Clipboard History** stops
  recording.
- macOS may ask whether OruCommand can read the clipboard (System Settings → Privacy & Security →
  Paste from Other Apps). Choose **Allow** for clipboard history to work.

## Troubleshooting

- **`↩` copies but doesn't paste, or windows don't move:** Accessibility is off. Open Settings →
  Permissions.
- **`⌥Space` does nothing:** another app has that shortcut. Open OruCommand from Applications and
  record a different one in Settings → Shortcuts.
- **Uninstall:** run `brew uninstall --cask orucommand`, or quit it (type `quit`) and delete the app.

## More

- [Building, signing and releasing](docs/development.md)
- [Product requirements](docs/PRD.md)

MIT licence. OruCommand is not affiliated with Raycast or Apple.
