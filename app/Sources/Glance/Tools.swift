#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import ServiceManagement
import SwiftUI

/// Links the bundled `glancectl` and `glanced` into a folder on PATH, so
/// agents and scripts find them. Symlinks into the bundle survive updates,
/// because `install.sh` replaces the app at the same path.
enum CLITools {
    static let names = ["glancectl", "glanced"]

    struct Folder: Identifiable, Equatable {
        var url: URL
        var onPath: Bool
        var writable: Bool
        var exists: Bool
        var id: String { url.path }
    }

    /// Folders worth offering, most likely on PATH first.
    static func folders(path: [String]) -> [Folder] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/bin"]
        let fm = FileManager.default
        return candidates.map { dir in
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
            let writable = exists ? fm.isWritableFile(atPath: dir) : dir.hasPrefix(home)
            return Folder(url: URL(fileURLWithPath: dir), onPath: path.contains(dir), writable: writable, exists: exists)
        }
        .sorted { ($0.onPath && $0.writable ? 0 : 1, $0.exists ? 0 : 1) < ($1.onPath && $1.writable ? 0 : 1, $1.exists ? 0 : 1) }
    }

    /// Where `name` is linked to this app's copy, if anywhere among `folders`.
    static func linked(_ name: String, in folders: [Folder]) -> URL? {
        guard let tool = AppPaths.tool(name)?.resolvingSymlinksInPath() else { return nil }
        for f in folders {
            let url = f.url.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path), url.resolvingSymlinksInPath() == tool { return url }
        }
        return nil
    }

    static func link(into folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names {
            guard let tool = AppPaths.tool(name) else { throw CLIError("\(name) is missing from the app bundle") }
            let target = folder.appendingPathComponent(name)
            if let attrs = try? fm.attributesOfItem(atPath: target.path) {
                if attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                    try fm.removeItem(at: target)
                } else {
                    throw CLIError("\(target.path) already exists and is not a link; remove it first")
                }
            }
            try fm.createSymbolicLink(at: target, withDestinationURL: tool)
        }
    }

    struct CLIError: Error, CustomStringConvertible {
        var description: String
        init(_ d: String) { description = d }
    }

    /// The PATH a login shell sees (apps started from Finder get a short one).
    static func loginPath() async -> [String] {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                p.arguments = ["-lic", "printf '%s' \"$PATH\""]
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                var result = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
                if (try? p.run()) != nil {
                    let deadline = Date().addingTimeInterval(3)
                    while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
                    if p.isRunning {
                        p.terminate()
                    } else {
                        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        let parts = text.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
                        if !parts.isEmpty { result = parts }
                    }
                }
                done.resume(returning: result)
            }
        }
    }
}

/// Launch at login through the system's login items.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static var statusText: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "On"
        case .notRegistered: return "Off"
        case .requiresApproval: return "Waiting for approval in System Settings > General > Login Items"
        case .notFound: return "Not available for this copy of the app"
        @unknown default: return "Unknown"
        }
    }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}

enum Relaunch {
    /// Quits and opens the app again (for settings read only at start).
    @MainActor static func now() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }
}
#endif
