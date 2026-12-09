import Foundation
import GlanceControl

/// `glancectl` and `glanced` on PATH, for the desktop app's Agent access
/// tab: where the copies beside this engine are, whether a shell finds them,
/// and links to them in a folder of the user's choice (macOS and Linux). On
/// Windows the folder with the programs goes on PATH instead; `info` names it.
enum CommandLineTools {
    static let names = ["glancectl", "glanced"]

    #if os(Windows)
    static let suffix = ".exe"
    static let separator: Character = ";"
    #else
    static let suffix = ""
    static let separator: Character = ":"
    #endif

    /// The folder this engine runs from; tests point it elsewhere.
    nonisolated(unsafe) static var bundleFolder: URL? = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
    /// PATH and HOME as the tools see them; tests point them elsewhere.
    nonisolated(unsafe) static var environment: [String: String]?

    static func bundled(_ name: String) -> URL? {
        guard let folder = bundleFolder else { return nil }
        let url = folder.appendingPathComponent(name + suffix)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static var path: [String] {
        let env = environment ?? ProcessInfo.processInfo.environment
        return (env["PATH"] ?? env["Path"] ?? "").split(separator: separator).map(String.init).filter { !$0.isEmpty }
    }

    /// Folders worth offering, the writable ones on PATH first.
    static func folders() -> [(path: String, onPath: Bool, writable: Bool, exists: Bool)] {
        #if os(Windows)
        return []
        #else
        let env = environment ?? ProcessInfo.processInfo.environment
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let fm = FileManager.default
        var candidates = ["\(home)/.local/bin", "\(home)/bin", "/usr/local/bin"]
        #if os(macOS)
        candidates.insert("/opt/homebrew/bin", at: 0)
        #endif
        let path = self.path
        return candidates.map { dir in
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
            let writable = exists ? fm.isWritableFile(atPath: dir) : dir.hasPrefix(home + "/")
            return (dir, path.contains(dir), writable, exists)
        }
        .sorted { a, b in
            (a.onPath && a.writable ? 0 : 1, a.exists ? 0 : 1) < (b.onPath && b.writable ? 0 : 1, b.exists ? 0 : 1)
        }
        #endif
    }

    /// The first `name` a shell with this PATH would run.
    static func onPath(_ name: String) -> URL? {
        for dir in path {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + suffix)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    /// `{folder, tools: [{name, bundled, onPath, same}], folders: [{path, onPath, writable, exists}], link: bool}`.
    static func info() -> [(String, StudioJSON?)] {
        let tools: [StudioJSON] = names.map { name in
            let mine = bundled(name)
            let found = onPath(name)
            let same = mine != nil && found?.resolvingSymlinksInPath().path == mine?.resolvingSymlinksInPath().path
            return .object([("name", .string(name)), ("bundled", StudioJSON(mine?.path)), ("onPath", StudioJSON(found?.path)), ("same", .bool(same))])
        }
        let env = environment ?? ProcessInfo.processInfo.environment
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 }
        let folders: [StudioJSON] = folders().map { f in
            .object([("path", .string(Studio.shownPath(f.path, home: home))), ("full", .string(f.path)), ("onPath", .bool(f.onPath)),
                     ("writable", .bool(f.writable)), ("exists", .bool(f.exists))])
        }
        #if os(Windows)
        let link = false
        #else
        let link = true
        #endif
        return [("folder", StudioJSON(bundleFolder?.path)), ("tools", .array(tools)), ("folders", .array(folders)), ("link", .bool(link))]
    }

    /// Links both tools into `folder` (made when missing). An old link is
    /// replaced; a file that is not a link is left alone and reported.
    static func link(into folder: String) throws {
        #if os(Windows)
        throw StudioError("on Windows, add \(bundleFolder?.path ?? "the app's folder") to PATH instead")
        #else
        let env = environment ?? ProcessInfo.processInfo.environment
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let expanded = folder.hasPrefix("~/") ? home + folder.dropFirst(1) : folder
        guard expanded.hasPrefix("/") else { throw StudioError("give the whole path of the folder") }
        let dir = URL(fileURLWithPath: expanded)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in names {
            guard let tool = bundled(name) else { throw StudioError("\(name) is not beside this engine") }
            let target = dir.appendingPathComponent(name)
            if let attrs = try? fm.attributesOfItem(atPath: target.path) {
                guard attrs[.type] as? FileAttributeType == .typeSymbolicLink else {
                    throw StudioError("\(Studio.shownPath(target.path)) already exists and is not a link; remove it first")
                }
                try fm.removeItem(at: target)
            }
            try fm.createSymbolicLink(at: target, withDestinationURL: tool)
        }
        #endif
    }
}
