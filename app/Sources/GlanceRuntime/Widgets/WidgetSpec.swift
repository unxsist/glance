import Foundation
#if os(Windows)
import GlanceScreens
#endif

/// What a widget script declares about itself in its header comment, e.g.
/// `// glance: interval=30 title="CI" timeout=20`.
public struct WidgetSpec: Equatable, Sendable {
    /// Seconds between runs of a script that exits. Nil: not declared (the
    /// script may run forever; if it exits it runs again after `defaultInterval`).
    public var interval: Double?
    public var title: String?
    /// Seconds to the first frame, and for a script with `interval`, to exit.
    public var timeout: Double = WidgetSpec.defaultTimeout
    /// Runtime for JavaScript and TypeScript: `bun`, `deno` or `node`.
    public var runtime: String?

    public static let defaultInterval = 60.0
    public static let defaultTimeout = 30.0
    public static let minimumInterval = 1.0

    public init() {}

    /// Seconds to wait after a clean exit.
    public var effectiveInterval: Double { max(WidgetSpec.minimumInterval, interval ?? WidgetSpec.defaultInterval) }

    /// Reads the header from the first 30 lines of a script.
    public static func parse(_ source: String) -> WidgetSpec {
        var spec = WidgetSpec()
        for line in source.split(maxSplits: 30, omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(30) {
            guard let range = line.range(of: "glance:") else { continue }
            let before = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            // Only in a comment: //, #, --, /*, * or ;.
            guard ["//", "#", "--", "/*", "*", ";", "/**"].contains(where: { before.hasPrefix($0) }) || before.isEmpty else { continue }
            for (key, value) in pairs(String(line[range.upperBound...])) {
                switch key.lowercased() {
                case "interval", "every", "refresh":
                    if let v = seconds(value), v > 0 { spec.interval = v }
                case "title", "name":
                    if !value.isEmpty { spec.title = value }
                case "timeout":
                    if let v = seconds(value), v > 0 { spec.timeout = min(v, 3600) }
                case "runtime":
                    spec.runtime = value.lowercased()
                default:
                    break
                }
            }
            break
        }
        return spec
    }

    /// `key=value key="quoted value"` pairs.
    static func pairs(_ text: String) -> [(String, String)] {
        var out: [(String, String)] = []
        var chars = Array(text.trimmingCharacters(in: .whitespaces))
        // Drop a closing `*/` so C-style headers work.
        if chars.count >= 2, chars[chars.count - 2] == "*", chars[chars.count - 1] == "/" { chars.removeLast(2) }
        var i = 0
        while i < chars.count {
            while i < chars.count, chars[i].isWhitespace { i += 1 }
            var key = ""
            while i < chars.count, chars[i] != "=", !chars[i].isWhitespace { key.append(chars[i]); i += 1 }
            guard i < chars.count, chars[i] == "=" else { continue }
            i += 1
            var value = ""
            if i < chars.count, chars[i] == "\"" || chars[i] == "'" {
                let quote = chars[i]
                i += 1
                while i < chars.count, chars[i] != quote { value.append(chars[i]); i += 1 }
                i += 1
            } else {
                while i < chars.count, !chars[i].isWhitespace { value.append(chars[i]); i += 1 }
            }
            if !key.isEmpty { out.append((key, value)) }
        }
        return out
    }

    /// "30", "30s", "5m", "1h" -> seconds.
    static func seconds(_ text: String) -> Double? {
        let t = text.lowercased()
        if t.hasSuffix("ms"), let v = Double(t.dropLast(2)) { return v / 1000 }
        if t.hasSuffix("s"), let v = Double(t.dropLast()) { return v }
        if t.hasSuffix("m"), let v = Double(t.dropLast()) { return v * 60 }
        if t.hasSuffix("h"), let v = Double(t.dropLast()) { return v * 3600 }
        return Double(t)
    }
}

/// Which files in the widget folder are widgets, and how to run them.
public enum WidgetFiles {
    public static let scriptExtensions: Set<String> = ["ts", "mts", "js", "mjs", "py", "sh"]

    /// Whether a file in the widget folder is a widget page. Helpers
    /// (`glance.ts`, names starting with `_` or `.`, `*.d.ts`) are not.
    public static func isWidget(_ url: URL, isExecutable: Bool) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix(".") || name.hasPrefix("_") || name.hasSuffix("~") { return false }
        if name.hasSuffix(".d.ts") { return false }
        let base = url.deletingPathExtension().lastPathComponent.lowercased()
        if base == "glance" || base == "readme" { return false }
        let ext = url.pathExtension.lowercased()
        if scriptExtensions.contains(ext) { return true }
        if ["json", "md", "txt", "lock", "yaml", "yml", "toml", "png", "gif", "jpg", "log"].contains(ext) { return false }
        return isExecutable
    }

    /// The widget's name: the file name without its extension.
    public static func name(of url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? url.lastPathComponent : base
    }
}

/// Finds interpreters. GUI apps on macOS start with a minimal PATH, so the
/// usual install locations are searched as well.
public struct InterpreterFinder: Sendable {
    public var searchPath: [String]

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        searchPath = InterpreterFinder.defaultSearchPath(environment: environment)
    }

    public init(searchPath: [String]) {
        self.searchPath = searchPath
    }

    public static func defaultSearchPath(environment: [String: String]) -> [String] {
        #if os(Windows)
        return HostSearchPath.directories(environment: environment)
        #else
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        var dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += [
            "\(home)/.bun/bin", "\(home)/.deno/bin", "\(home)/.local/share/mise/shims", "\(home)/.volta/bin",
            "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
        ]
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
        #endif
    }

    /// The PATH to give child processes: the search path, so tools such as
    /// `gh` and `git` are found from a GUI app as well.
    #if os(Windows)
    public var pathVariable: String { searchPath.joined(separator: ";") }
    #else
    public var pathVariable: String { searchPath.joined(separator: ":") }
    #endif

    public func find(_ program: String) -> URL? {
        #if os(Windows)
        return HostSearchPath.findWindows(program, in: searchPath).map { URL(fileURLWithPath: $0) }
        #else
        for dir in searchPath {
            let path = (dir as NSString).appendingPathComponent(program)
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
        #endif
    }

    public static let javaScriptRuntimes = ["bun", "node", "deno"]

    /// The command line that runs a script, or a readable reason why none can.
    public func command(for script: URL, runtime preferred: String? = nil, isExecutable: Bool) -> Result<(URL, [String]), WidgetError> {
        let ext = script.pathExtension.lowercased()
        switch ext {
        case "ts", "mts", "js", "mjs":
            var order = InterpreterFinder.javaScriptRuntimes
            if let preferred, let i = order.firstIndex(of: preferred) { order.remove(at: i); order.insert(preferred, at: 0) }
            for name in order {
                guard let exe = find(name) else { continue }
                let typescript = ext == "ts" || ext == "mts"
                switch name {
                case "bun": return .success((exe, ["run", "--silent", script.path]))
                case "deno": return .success((exe, ["run", "--allow-all", "--quiet", "--no-prompt", script.path]))
                default:
                    // Type stripping is the default from Node 23.6; the flag
                    // turns it on for 22.6+ and is accepted by later versions.
                    let flags = typescript ? ["--experimental-strip-types", "--disable-warning=ExperimentalWarning"] : []
                    return .success((exe, flags + [script.path]))
                }
            }
            return .failure(.noInterpreter("No JavaScript runtime found. Install bun, deno or node (22.6 or later for TypeScript)."))
        case "py":
            guard let python = find("python3") ?? find("python") else { return .failure(.noInterpreter("python3 not found.")) }
            return .success((python, ["-u", script.path]))
        case "sh":
            #if os(Windows)
            // Git for Windows puts only its `cmd` folder on the PATH; its sh is in `bin`.
            let programFiles = ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:\\Program Files"
            let gitShell = URL(fileURLWithPath: programFiles + "\\Git\\bin\\sh.exe")
            guard let shell = find("sh") ?? find("bash") ?? (FileManager.default.fileExists(atPath: gitShell.path) ? gitShell : nil) else {
                return .failure(.noInterpreter("No sh found. Install Git for Windows, or write the widget in TypeScript or Python."))
            }
            return .success((shell, [script.path]))
            #else
            return .success((find("sh") ?? URL(fileURLWithPath: "/bin/sh"), [script.path]))
            #endif
        default:
            if isExecutable { return .success((script, [])) }
            return .failure(.noInterpreter("Don't know how to run .\(ext) files. Use .ts, .js, .mjs, .py or .sh, or make the file executable."))
        }
    }
}

public enum WidgetError: Error, Equatable, CustomStringConvertible {
    case noInterpreter(String)
    case launch(String)
    case exited(Int32)
    case signalled(Int32)
    case timeout(String)
    case noOutput
    case badOutput(String)
    case runaway(String)
    case reported(String)

    public var description: String {
        switch self {
        case .noInterpreter(let s): return s
        case .launch(let s): return "Could not start: \(s)"
        case .exited(let code): return "Exited with status \(code)."
        case .signalled(let sig): return "Killed by signal \(sig)."
        case .timeout(let s): return s
        case .noOutput: return "Exited without printing a frame."
        case .badOutput(let s): return s
        case .runaway(let s): return s
        case .reported(let s): return s
        }
    }
}
