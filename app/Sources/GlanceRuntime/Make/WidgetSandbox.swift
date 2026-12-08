import Foundation

/// Runs a program so that it can read the machine and use the network, but
/// write only into the folders it is given (plus a private `/tmp`). The page
/// maker uses it for code nobody has approved yet: the draft widget when it
/// is checked, and the commands the generating agent tries while it looks
/// for data. It stops a draft from deleting or editing your files; it does
/// not stop it from reading them or talking to the network, which a widget
/// needs to do its job (see docs/make.md, "Trust").
///
/// - Linux: bubblewrap (`bwrap`), the same tool Flatpak and Claude Code use.
/// - macOS: `sandbox-exec` with a profile that denies file writes.
/// - Elsewhere, or when the tool is missing or cannot start (for example
///   inside another sandbox), the program runs as is and `kind` says `.none`.
public struct WidgetSandbox: Sendable {
    public enum Kind: String, Sendable {
        case bubblewrap, seatbelt, none
    }

    public let kind: Kind
    let tool: URL?

    /// Detects what this machine offers, once per process. `GLANCE_SANDBOX=off`
    /// turns it off (for debugging a widget that behaves differently inside).
    public static let detected: WidgetSandbox = detect(environment: ProcessInfo.processInfo.environment)

    public static func detect(environment: [String: String]) -> WidgetSandbox {
        if environment["GLANCE_SANDBOX"] == "off" { return WidgetSandbox(kind: .none, tool: nil) }
        #if os(macOS)
        let exec = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        if FileManager.default.isExecutableFile(atPath: exec.path) { return WidgetSandbox(kind: .seatbelt, tool: exec) }
        return WidgetSandbox(kind: .none, tool: nil)
        #else
        let finder = InterpreterFinder(environment: environment)
        guard let bwrap = finder.find("bwrap") else { return WidgetSandbox(kind: .none, tool: nil) }
        // Nested in another sandbox (Codex runs its commands in one) user
        // namespaces are often unavailable; find out before relying on it.
        guard runs(bwrap, ["--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--die-with-parent", "/bin/sh", "-c", "exit 0"]) else {
            return WidgetSandbox(kind: .none, tool: nil)
        }
        return WidgetSandbox(kind: .bubblewrap, tool: bwrap)
        #endif
    }

    public init(kind: Kind, tool: URL?) {
        self.kind = kind
        self.tool = tool
    }

    public static let none = WidgetSandbox(kind: .none, tool: nil)

    /// A plain-language line for reports: what the sandbox does here.
    public var summary: String {
        switch kind {
        case .bubblewrap: return "sandboxed with bubblewrap: reads and network allowed, writes only to the folder it was given"
        case .seatbelt: return "sandboxed with sandbox-exec: reads and network allowed, writes only to the folder it was given"
        case .none: return "not sandboxed (no bubblewrap or sandbox-exec available here)"
        }
    }

    /// The command line that runs `executable arguments` confined to
    /// writing in `writable` (folders that exist) and a private temp folder.
    /// Everything else is readable; `readable` names folders under `/tmp`
    /// that must stay visible over the private one (the widget's own).
    public func wrap(_ executable: URL, _ arguments: [String], writable: [URL], readable: [URL] = []) -> (URL, [String]) {
        guard let tool else { return (executable, arguments) }
        let dirs = writable.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        let seen = readable.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        switch kind {
        case .bubblewrap:
            var args = ["--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp", "--die-with-parent",
                        "--setenv", "TMPDIR", "/tmp"]
            for dir in seen where !dirs.contains(dir) { args += ["--ro-bind", dir, dir] }
            for dir in dirs { args += ["--bind", dir, dir] }
            // Deno caches compiled TypeScript; give it somewhere it may write.
            if let first = dirs.first { args += ["--setenv", "DENO_DIR", first + "/.cache/deno"] }
            return (tool, args + ["--", executable.path] + arguments)
        case .seatbelt:
            let allowed = (dirs + ["/private/tmp", "/private/var/folders"]).map { "(subpath \"\(WidgetSandbox.escape($0))\")" }.joined(separator: " ")
            let profile = "(version 1)(allow default)(deny file-write*)(allow file-write* \(allowed) (literal \"/dev/null\") (literal \"/dev/tty\") (regex #\"^/dev/fd/\"))"
            return (tool, ["-p", profile, executable.path] + arguments)
        case .none:
            return (executable, arguments)
        }
    }

    static func escape(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Runs a short command and says whether it exited 0 within 5 seconds.
    static func runs(_ executable: URL, _ arguments: [String]) -> Bool {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let deadline = Date().addingTimeInterval(5)
        while p.isRunning, Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return false }
        return p.terminationStatus == 0
    }
}
