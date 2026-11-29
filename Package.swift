// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "swift-terminal",
  platforms: [
    .macOS(.v26)
  ],
  products: [
    .library(
      name: "Terminal",
      targets: ["Terminal"]
    )
  ],
  targets: [
    .binaryTarget(
      name: "GhosttyVt",
      path: "vendor/ghostty-vt.xcframework"
    ),
    .target(name: "CTerminalPTY"),
    .target(name: "TerminalSession", dependencies: ["GhosttyVt", "CTerminalPTY"]),
    .target(
      name: "Terminal",
      dependencies: ["GhosttyVt", "TerminalSession"],
      resources: [
        .copy("Resources/ghostty-resources")
      ],
      swiftSettings: [
        .enableUpcomingFeature("ApproachableConcurrency")
      ],
      linkerSettings: [
        .linkedFramework("CoreText"),
        .linkedFramework("Carbon"),
        .linkedFramework("CoreGraphics"),
        .linkedFramework("QuartzCore")
      ]
    ),
    .executableTarget(
      name: "RexProbe",
      dependencies: ["TerminalSession"]
    ),
    // Exercise the app's restoration callbacks without launching the GUI.
    .testTarget(
      name: "SwiftTerminalAppTests",
      dependencies: ["Terminal", "TerminalSession"],
      path: "App/SwiftTerminal",
      exclude: ["SwiftTerminal.xcodeproj", "SwiftTerminal/SwiftTerminalApp.swift"],
      swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
    .testTarget(
      name: "TerminalTests",
      dependencies: ["Terminal", "TerminalSession"],
      swiftSettings: [
        .enableUpcomingFeature("ApproachableConcurrency")
      ]
    )
  ],
  swiftLanguageModes: [.v6]
)
