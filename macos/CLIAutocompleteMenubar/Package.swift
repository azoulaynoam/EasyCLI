// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CLIAutocompleteMenubar",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "CLIAutocompleteMenubar", targets: ["CLIAutocompleteMenubar"]),
    ],
    targets: [
        .executableTarget(
            name: "CLIAutocompleteMenubar",
            path: "Sources"
        ),
    ]
)