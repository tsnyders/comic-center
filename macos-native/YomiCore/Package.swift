// swift-tools-version: 6.2
import PackageDescription

// The Yomi engine: models, sources, networking, storage and backup import.
// No SwiftUI or AppKit here, so `swift build` and `swift test` run on Linux too.
let package = Package(
    name: "YomiCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "YomiCore", targets: ["YomiCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    ],
    targets: [
        .target(
            name: "YomiCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "YomiCoreTests",
            dependencies: ["YomiCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
