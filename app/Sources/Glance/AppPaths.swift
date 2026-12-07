import Foundation
import GlanceRuntime

/// Where the app finds what `scripts/build-app.sh` bundles, with the source
/// tree as a fallback so `swift run Glance --doctor` works in a checkout.
enum AppPaths {
    /// The repository root, from this file's location (development builds only).
    static let sourceRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// `Contents/Resources/<bundled>` when it exists, else `<repo>/<source>`.
    static func resource(_ bundled: String, source: String) -> URL? {
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent(bundled)) }
        candidates.append(sourceRoot.appendingPathComponent(source))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static var firmware: URL? {
        resource("Firmware/glance-esp32-2432s024.bin", source: "docs/flash/glance-esp32-2432s024.bin")
    }
    static var widgetExamples: URL? { resource("Widgets/examples", source: "widgets/examples") }
    static var widgetHelper: URL? { resource("Widgets/glance.ts", source: "widgets/glance.ts") }
    static var fonts: URL? { resource("Fonts", source: "art/fonts-src") }
    static var bezel: URL? { resource("bezel.png", source: "app/Support/bezel.png") }
    static var bezelInfo: URL? { resource("bezel.json", source: "app/Support/bezel.json") }

    /// A command-line tool shipped next to the app's executable
    /// (`Contents/MacOS/glancectl`), or built next to it in `.build`.
    static func tool(_ name: String) -> URL? {
        guard let dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() else { return nil }
        let url = dir.appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// The app bundle, when running from one.
    static var bundle: URL? {
        let url = Bundle.main.bundleURL
        return url.pathExtension == "app" ? url : nil
    }

    /// `~/Library/Logs/Glance` on macOS, the config folder elsewhere.
    static var logs: URL {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Glance")
        #else
        return GlanceConfig.configDirectory.appendingPathComponent("logs")
        #endif
    }

    static var logFile: URL { logs.appendingPathComponent("glance.log") }
}

enum AppInfo {
    static var version: String {
        if let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { return v }
        let file = AppPaths.sourceRoot.appendingPathComponent("VERSION")
        if let v = try? String(contentsOf: file, encoding: .utf8) { return v.trimmingCharacters(in: .whitespacesAndNewlines) + "-dev" }
        return "dev"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    /// The git commit the release was built from (written by build-app.sh).
    static var commit: String? {
        Bundle.main.object(forInfoDictionaryKey: "GlanceCommit") as? String
    }
}

/// Appends the engine's log lines to `~/Library/Logs/Glance/glance.log`,
/// keeping the previous run's file as `glance.1.log`.
final class LogFile: @unchecked Sendable {
    static let shared = LogFile()
    private let queue = DispatchQueue(label: "glance.log")
    private var handle: FileHandle?
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    /// Recent lines, newest last, for the studio.
    private(set) var recent: [String] = []
    var echo = false

    func open() {
        queue.sync {
            guard handle == nil else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: AppPaths.logs, withIntermediateDirectories: true)
            let file = AppPaths.logFile
            let old = AppPaths.logs.appendingPathComponent("glance.1.log")
            if fm.fileExists(atPath: file.path) {
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: file, to: old)
            }
            fm.createFile(atPath: file.path, contents: nil)
            handle = try? FileHandle(forWritingTo: file)
        }
    }

    func write(_ line: String) {
        let stamped = "\(formatter.string(from: Date())) \(line)"
        queue.async { [self] in
            recent.append(stamped)
            if recent.count > 400 { recent.removeFirst(recent.count - 400) }
            handle?.write(Data((stamped + "\n").utf8))
            if echo { print(stamped) }
        }
    }

    func snapshot() -> [String] { queue.sync { recent } }
}
