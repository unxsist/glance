// swift-tools-version: 6.0
import PackageDescription

// Every library here is platform-neutral (Foundation only, plus the system's
// zlib through `CZlib` and its crypto library) and is built and tested on
// Linux and Windows as well as macOS.
// Only the `Glance` app target is macOS
// code; on other hosts it compiles to a stub so `swift test` works anywhere.
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

func library(_ name: String, _ dependencies: [Target.Dependency] = ["GlanceCore"], linker: [LinkerSetting] = []) -> [Target] {
    [
        .target(name: name, dependencies: dependencies, swiftSettings: v5, linkerSettings: linker),
        .testTarget(name: name + "Tests", dependencies: [.byName(name: name)] + dependencies, swiftSettings: v5),
    ]
}

/// The Windows-only C calls, for the targets that use them.
let windowsC: Target.Dependency = .target(name: "CGlanceWin", condition: .when(platforms: [.windows]))

func tool(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
    .executableTarget(name: name, dependencies: dependencies, swiftSettings: v5)
}

let package = Package(
    name: "Glance",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Glance", targets: ["Glance"]),
        .library(name: "GlanceCore", targets: ["GlanceCore"]),
    ],
    targets:
        // Drawing, fonts, assets, the screen runtime and the HUD kit.
        library("GlanceCore", [])
        // Wire protocol to the boards: framing, frame encoder, virtual board.
        // DEFLATE565 frames are compressed with the system's zlib.
        // The Wi-Fi link's cryptography is the system's: CryptoKit on macOS,
        // OpenSSL through `COpenSSL` on Linux, CNG (bcrypt) on Windows.
        + [.systemLibrary(name: "CZlib")]
        // Windows has no system zlib; there the encoder is GlanceCore's own.
        + library("GlanceProtocol", ["GlanceCore", .target(name: "CZlib", condition: .when(platforms: [.macOS, .linux])),
                                     .target(name: "COpenSSL", condition: .when(platforms: [.linux]))],
                  linker: [.linkedLibrary("bcrypt", .when(platforms: [.windows]))])
        // OpenCode client, live event stream and the cockpit state store.
        + library("GlanceCockpit")
        // What agents use to drive a board: cards, draw commands, HTTP API, MCP.
        + library("GlanceControl")
        // Serial ports: open, configure, read and write, watch for hot-plug.
        // On Windows, SetupAPI (through `CWindows`) finds the COM ports.
        + [.systemLibrary(name: "CWindows")]
        + library("GlanceSerial", ["GlanceCore", .target(name: "CWindows", condition: .when(platforms: [.windows]))])
        // Windows calls that are COM, WinRT or SSPI, in C so the SDK's headers
        // declare them: SChannel TLS, the media controls (now playing), Core
        // Audio, display brightness, the session's lock state, and the
        // sandbox's integrity labels, token and job. Empty on other systems.
        + [.target(name: "CGlanceWin", linkerSettings: ["secur32", "crypt32", "ws2_32", "ole32", "oleaut32", "runtimeobject", "shcore", "wtsapi32", "user32", "winmm", "dxva2", "advapi32"].map { .linkedLibrary($0, .when(platforms: [.windows])) })]
        // Every page a board can show: cockpit, clock, vitals and the rest.
        + library("GlanceScreens", ["GlanceCore", "GlanceCockpit", "GlanceControl", windowsC])
        // 3D printers on the local network, for the printer page: a small MQTT
        // client over TLS. TLS is the system's: Network.framework on macOS,
        // OpenSSL through `COpenSSL` on Linux, SChannel on Windows.
        + [.systemLibrary(name: "COpenSSL")]
        + library("GlancePrinters", ["GlanceCore", "GlanceControl", "GlanceScreens", .target(name: "COpenSSL", condition: .when(platforms: [.linux])), windowsC])
        // The engine: boards, sessions, decks, config, widgets. Headless and
        // platform-neutral, so the whole product runs (and is tested) on Linux.
        + library("GlanceRuntime", ["GlanceCore", "GlanceProtocol", "GlanceCockpit", "GlanceControl", "GlanceSerial", "GlanceScreens", "GlancePrinters", windowsC])
        + [
            tool("Glance", ["GlanceCore", "GlanceProtocol", "GlanceCockpit", "GlanceControl", "GlanceSerial", "GlanceScreens", "GlanceRuntime"]),
            tool("glanced", ["GlanceCore", "GlanceProtocol", "GlanceCockpit", "GlanceControl", "GlanceSerial", "GlanceScreens", "GlanceRuntime"]),
            tool("glance-sim", ["GlanceCore", "GlanceCockpit", "GlanceControl", "GlanceProtocol", "GlanceScreens"]),
            tool("glance-proto", ["GlanceCore", "GlanceProtocol"]),
            tool("glance-watch", ["GlanceCore", "GlanceCockpit"]),
            tool("glancectl", ["GlanceCore", "GlanceControl", "GlanceScreens", "GlancePrinters"]),
        ]
)
