// swift-tools-version: 6.0
import PackageDescription

// GlanceCore is platform-neutral and unit-tested on Linux and macOS.
// Glance is the macOS app; on other hosts it compiles to a stub so
// `swift test` keeps working everywhere.
let package = Package(
    name: "Glance",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Glance", targets: ["Glance"]),
        .library(name: "GlanceCore", targets: ["GlanceCore"]),
    ],
    targets: [
        .target(
            name: "GlanceCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Glance",
            dependencies: ["GlanceCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "glance-sim",
            dependencies: ["GlanceCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "glancectl",
            dependencies: ["GlanceCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "glance-watch",
            dependencies: ["GlanceCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "glance-proto",
            dependencies: ["GlanceCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "GlanceCoreTests",
            dependencies: ["GlanceCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
