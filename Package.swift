// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Unspool",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .executable(name: "Unspool", targets: ["Unspool"]),
        // Shared with the iPhone app (ios/), which links it as a package dependency.
        .library(name: "UnspoolCore", targets: ["UnspoolCore"]),
    ],
    dependencies: [
        // Self-updating for the Mac app ("Check for Updates…"): the standard open-source updater.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        // Foundation-only logic (files, frontmatter, links, activity). Unit-tested.
        .target(
            name: "UnspoolCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The AppKit app. SwiftUI/WidgetKit are OK where they add a feature (the user accepts the RAM).
        .executableTarget(
            name: "Unspool",
            dependencies: ["UnspoolCore", .product(name: "Sparkle", package: "Sparkle")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "UnspoolCoreTests",
            dependencies: ["UnspoolCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
