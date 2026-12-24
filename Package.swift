// swift-tools-version:5.9
import PackageDescription

// OruCommandCore holds everything that has no UI and can be unit-tested: matching, ranking,
// the shortcut model. OruCommand is the AppKit app. The tests are a plain executable so they
// run with the Command Line Tools alone (no XCTest). Build with `make`, not `swift build`:
// the Makefile makes the universal binary and the .app bundle.
let package = Package(
    name: "OruCommand",
    platforms: [.macOS(.v13)],
    // The three features are UI-free packages of their own, each with its own tests and demo.
    dependencies: [
        .package(path: "Packages/ClipboardKit"),
        .package(path: "Packages/EmojiKit"),
        .package(path: "Packages/WindowKit"),
    ],
    targets: [
        .target(name: "OruCommandCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "OruCommand", dependencies: ["OruCommandCore", "ClipboardKit", "EmojiKit", "WindowKit"]),
        .executableTarget(name: "OruCommandCoreTests", dependencies: ["OruCommandCore"],
                          path: "Tests/OruCommandCoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
