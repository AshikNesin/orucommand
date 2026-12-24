// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EmojiKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "EmojiKit", targets: ["EmojiKit"]),
        .executable(name: "emojikit-demo", targets: ["emojikit-demo"]),
    ],
    targets: [
        // The library. UI-free, no network, no dependencies.
        .target(
            name: "EmojiKit",
            resources: [.copy("Resources/emoji.tsv")]
        ),
        // Command-line demo: `swift run -c release emojikit-demo thumbs up`.
        .executableTarget(name: "emojikit-demo", dependencies: ["EmojiKit"]),
        // Build-time data generator. Reads local copies of the Unicode files; it never downloads.
        // Run it through Scripts/update-emoji-data.sh, which does the downloading.
        .executableTarget(name: "emojikit-generate", dependencies: ["EmojiKit"]),
        .testTarget(name: "EmojiKitTests", dependencies: ["EmojiKit"]),
    ]
)
