# Building, signing and releasing

## Build from source

Requires the Xcode Command Line Tools (`xcode-select --install`). There is no Xcode project and
there are no third-party dependencies.

```sh
git clone https://github.com/AshikNesin/orucommand.git
cd orucommand
make install          # builds build/OruCommand.app and copies it to /Applications
```

```sh
make            # build build/OruCommand.app (universal)
make run        # build and launch
make install    # install to /Applications and launch the new build
make test       # run the unit tests
make budgets    # measure the performance budgets on the built app; fails if one is missed
make release    # Developer ID sign, notarize and zip (see below)
make icon       # redraw Resources/AppIcon.icns after changing scripts/make-icon.swift
make clean
```

## Layout

- `Sources/OruCommandCore`: matching, ranking, usage history and the shortcut registry. No UI.
- `Sources/OruCommand`: the app: panel, launcher, the three feature modes and Settings.
- `Packages/ClipboardKit`, `Packages/EmojiKit`, `Packages/WindowKit`: the engines behind the
  clipboard, emoji and window features. Each is a standalone package with its own README and
  tests (`swift test` inside the package).

## Testing end to end

`make test` covers matching, ranking, storage and shortcuts. For the app itself there is a
scripted driver:

```sh
make testbuild
open -n build/test/OruCommand.app --args --data-dir "$PWD/build/test-data" --hidden
build/obj/dbg show
build/obj/dbg type saf
build/obj/dbg key return            # or: key down, key tab, key return cmd
build/obj/dbg state /tmp/state.json # what the panel is showing, as JSON
```

The driver (`Sources/OruCommand/DebugTools.swift`) is only compiled into `make testbuild`, never
into a normal or release build.

## Performance budgets

`make budgets` starts the built app with a scratch data folder and a made-up 500-item clipboard
history, has it open the panel and type in every mode, then watches it idle. It prints each budget
from `docs/PRD.md` with the measured value and exits non-zero if one is missed. The panel flashes
on screen while it runs.

## Signing a local build

By default the app is ad-hoc signed, so macOS ties the Accessibility permission to that exact
build and asks again after every rebuild. To avoid this, sign with your own certificate by putting
`SIGN_ID := <identity or SHA-1>` in a `local.mk` file (gitignored). List your identities with
`security find-identity -v -p codesigning`.

## Releasing a notarized build

`make release` signs a copy of the app with your **Developer ID** certificate (hardened runtime
and secure timestamp), sends it to Apple's notary service, staples the ticket, and writes
`build/release/OruCommand-<version>.zip`. Your everyday build in `build/` isn't changed.

One-time setup:

1. A **Developer ID Application** certificate in your keychain.
2. Notary credentials stored in the keychain, using an app-specific password from
   [account.apple.com](https://account.apple.com):
   ```sh
   xcrun notarytool store-credentials orucommand --apple-id <you@example.com> --team-id <TEAMID>
   ```

The defaults are `RELEASE_ID := Developer ID Application: Nesin Technologies LLP (G6F5XSRP34)` and
`NOTARY_PROFILE := orucommand`; override either in `local.mk`. The version comes from
`CFBundleShortVersionString` in `Resources/Info.plist`.

## Publishing

1. Create a GitHub release tagged `v<version>` with `build/release/OruCommand-<version>.zip` attached.
2. Update `version` and `sha256` in `Casks/orucommand.rb` in
   [AshikNesin/homebrew-tap](https://github.com/AshikNesin/homebrew-tap).
