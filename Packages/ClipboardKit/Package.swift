// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClipboardKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ClipboardKit", targets: ["ClipboardKit"]),
        .executable(name: "clipboardkit-demo", targets: ["clipboardkit-demo"]),
    ],
    targets: [
        .target(
            name: "ClipboardKit",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "clipboardkit-demo",
            dependencies: ["ClipboardKit"]
        ),
        .testTarget(
            name: "ClipboardKitTests",
            dependencies: ["ClipboardKit"]
        ),
    ]
)
