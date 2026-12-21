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
        // AES-CBC and PBKDF2 for passphrase backups (CryptoKit has neither); MD5 for MangaTaro.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.3.0"),
        // HTML parsing for the scraped sources; pure Swift, so it builds on Linux too.
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.9.6"),
    ],
    targets: [
        .target(
            name: "YomiCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
            ]
        ),
        .testTarget(
            name: "YomiCoreTests",
            dependencies: ["YomiCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
