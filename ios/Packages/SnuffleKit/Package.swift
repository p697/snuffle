// swift-tools-version: 6.0
import PackageDescription

// Everything the app and its widgets share: models, the connectors and their clients, demo data and storage.
// It builds for macOS too, so `swift test` runs the logic tests without a simulator.
let package = Package(
    name: "SnuffleKit",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "SnuffleKit", targets: ["SnuffleKit"])
    ],
    targets: [
        .target(name: "SnuffleKit", resources: [.process("Resources")]),
        // 问问's evaluation (`swift run AskEval`, see its README); a macOS tool, never part of the app.
        .executableTarget(name: "AskEval", dependencies: ["SnuffleKit"], exclude: ["README.md", "questions.json"]),
        .testTarget(
            name: "SnuffleKitTests",
            dependencies: ["SnuffleKit"],
            // Read by path (`LegacyStorageTests`), so `swift test` and Xcode find them alike.
            exclude: ["Fixtures"]
        )
    ]
)
