// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AutoAnalyst",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AutoAnalyst", targets: ["AutoAnalyst"]),
        .library(name: "AutoAnalystCore", targets: ["AutoAnalystCore"]),
    ],
    targets: [
        // Pure-Swift logic: models, parameter registry, screener, data providers,
        // Claude client, storage. No SwiftUI/AppKit imports here.
        .target(name: "AutoAnalystCore"),
        // The macOS SwiftUI app.
        .executableTarget(name: "AutoAnalyst", dependencies: ["AutoAnalystCore"]),
        .testTarget(name: "AutoAnalystCoreTests", dependencies: ["AutoAnalystCore"]),
    ]
)
