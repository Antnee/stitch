// swift-tools-version: 6.0
import PackageDescription

let settings: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Stitch",
    platforms: [.macOS(.v15)],
    targets: [
        // Matching, arranging and rendering. No UI.
        .target(name: "StitchCore", swiftSettings: settings),
        // Generates synthetic clips with a known correct order.
        .target(name: "StitchDemo", dependencies: ["StitchCore"], swiftSettings: settings),
        .executableTarget(name: "stitch-cli", dependencies: ["StitchCore", "StitchDemo"], swiftSettings: settings),
        .executableTarget(name: "Stitch", dependencies: ["StitchCore"], swiftSettings: settings),
        .testTarget(name: "StitchCoreTests", dependencies: ["StitchCore", "StitchDemo"], swiftSettings: settings),
    ]
)
