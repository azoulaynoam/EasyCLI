// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EasyCLIMenubar",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "EasyCLIMenubar", targets: ["EasyCLIMenubar"]),
    ],
    targets: [
        .executableTarget(
            name: "EasyCLIMenubar",
            path: "Sources"
        ),
    ]
)