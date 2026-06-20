// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "swift-terminal",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(
            name: "Terminal",
            targets: ["Terminal"]
        ),
    ],
    targets: [
        .binaryTarget(
            name: "GhosttyKit",
            path: "vendor/GhosttyKit.xcframework"
        ),
        .target(
            name: "Terminal",
            dependencies: ["GhosttyKit"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOSurface"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
            ]
        ),
        .testTarget(
            name: "TerminalTests",
            dependencies: ["Terminal"],
            swiftSettings: [
                .enableUpcomingFeature("ApproachableConcurrency"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
