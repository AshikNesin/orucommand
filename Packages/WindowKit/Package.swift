// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WindowKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "WindowKit", targets: ["WindowKit"]),
        .executable(name: "windowkit-demo", targets: ["windowkit-demo"]),
    ],
    targets: [
        .target(name: "WindowKit"),
        .executableTarget(name: "windowkit-demo", dependencies: ["WindowKit"]),
        .testTarget(name: "WindowKitTests", dependencies: ["WindowKit"]),
    ]
)
