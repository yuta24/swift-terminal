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
    ),
    .library(name: "Mods", targets: ["Mods"])
  ],
  targets: [
    .binaryTarget(
      name: "GhosttyVt",
      path: "vendor/ghostty-vt.xcframework"
    ),
    .target(name: "CTerminalPTY"),
    .target(
      name: "CQuickJS",
      exclude: ["LICENSE", "README.md"],
      // QuickJS interpreter frames are much larger at -O0, especially on GCD worker stacks.
      cSettings: [.unsafeFlags(["-O2"], .when(configuration: .debug))]
    ),
    .target(name: "Mods", dependencies: ["CQuickJS"]),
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
      dependencies: ["Terminal", "TerminalSession", "Mods"],
      path: "App/SwiftTerminal",
      exclude: ["SwiftTerminal.xcodeproj", "SwiftTerminal/SwiftTerminalApp.swift"],
      swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
    .testTarget(name: "ModsTests", dependencies: ["Mods"]),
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
