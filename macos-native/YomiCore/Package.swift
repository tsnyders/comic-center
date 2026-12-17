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
        // AES-CBC and PBKDF2 for passphrase backups; CryptoKit has neither.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.3.0"),
    ],
    targets: [
        .target(
            name: "YomiCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
            ]
        ),
        .testTarget(
            name: "YomiCoreTests",
            dependencies: ["YomiCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
