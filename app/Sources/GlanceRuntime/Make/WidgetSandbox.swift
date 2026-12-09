import Foundation
#if os(Windows)
import GlanceCore
#endif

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

    /// Why widgets and the page maker are off on Windows: a widget is a
    /// program with the user's rights, and Windows has no sandbox Glance
    /// can put one in without installing anything.
    public static let windowsRefusal = "Glance runs widgets only inside a sandbox, and has none on Windows yet, so widgets and making pages are off here. The pages that come with Glance work."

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
    /// Everything else is readable except `hidden` and `alwaysHidden` (Glance's
    /// own config with the control token, the user's service managers);
    /// `readable` names folders under `/tmp` that must stay visible over the
    /// private one (the widget's own); `protected` are files inside a
    /// writable folder that must stay as they are (the agent's `./try`).
    ///
    /// On Linux the program also gets its own process namespace and session,
    /// so nothing it starts outlives it and it cannot type into the terminal.
    public func wrap(_ executable: URL, _ arguments: [String], writable: [URL], readable: [URL] = [], hidden: [URL] = [],
                     protected: [URL] = []) -> (URL, [String]) {
        guard let tool else { return (executable, arguments) }
        let dirs = writable.map(Self.real)
        let seen = readable.map(Self.real)
        let keep = protected.map(Self.real).filter { FileManager.default.fileExists(atPath: $0) }
        let fm = FileManager.default
        // Hiding a folder that holds one we must use (or the home folder)
        // would hide too much: then only the file itself is hidden.
        var hideDirs: [String] = [], hideFiles: [String] = []
        for url in hidden + Self.alwaysHidden() {
            let path = Self.real(url)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), path != "/" else { continue }
            if isDir.boolValue {
                let home = Self.real(fm.homeDirectoryForCurrentUser)
                if path == home || (dirs + seen).contains(where: { $0 == path || $0.hasPrefix(path + "/") }) { continue }
                if !hideDirs.contains(path) { hideDirs.append(path) }
            } else if !hideFiles.contains(path) {
                hideFiles.append(path)
            }
        }
        switch kind {
        case .bubblewrap:
            var args = ["--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/tmp", "--die-with-parent",
                        "--unshare-pid", "--new-session", "--setenv", "TMPDIR", "/tmp"]
            for dir in hideDirs { args += ["--tmpfs", dir] }
            for file in hideFiles { args += ["--ro-bind", "/dev/null", file] }
            for dir in seen where !dirs.contains(dir) { args += ["--ro-bind", dir, dir] }
            for dir in dirs { args += ["--bind", dir, dir] }
            for file in keep { args += ["--ro-bind", file, file] }
            // Deno caches compiled TypeScript; give it somewhere it may write.
            if let first = dirs.first { args += ["--setenv", "DENO_DIR", first + "/.cache/deno"] }
            return (tool, args + ["--", executable.path] + arguments)
        case .seatbelt:
            func paths(_ list: [String], _ kind: String) -> String { list.map { "(\(kind) \"\(WidgetSandbox.escape($0))\")" }.joined(separator: " ") }
            let allowed = paths(dirs + ["/private/tmp", "/private/var/folders"], "subpath")
            var profile = "(version 1)(allow default)(deny file-write*)(allow file-write* \(allowed) (literal \"/dev/null\") (literal \"/dev/tty\") (regex #\"^/dev/fd/\"))"
            if !keep.isEmpty { profile += "(deny file-write* \(paths(keep, "literal")))" }
            if !hideDirs.isEmpty || !hideFiles.isEmpty {
                profile += "(deny file-read* \(paths(hideDirs, "subpath")) \(paths(hideFiles, "literal")))"
                profile += "(allow file-read* \(paths(dirs + seen, "subpath")))"
            }
            // Programs that hand work to launchd or another app, which would run it outside the sandbox.
            profile += "(deny process-exec (literal \"/bin/launchctl\") (literal \"/usr/bin/open\") (literal \"/usr/bin/osascript\"))"
            return (tool, ["-p", profile, executable.path] + arguments)
        case .none:
            return (executable, arguments)
        }
    }

    static func real(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    /// Hidden from every sandboxed program: Glance's own config folder (the
    /// control token, wireless keys, deck approvals), the user's runtime
    /// folder (D-Bus, through which `systemd-run --user` would run anything
    /// outside the sandbox; the ssh and gpg agents) and the Docker socket.
    public static func alwaysHidden(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var list = [home.appendingPathComponent(".config/glance")]
        if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty { list.append(URL(fileURLWithPath: xdg).appendingPathComponent("glance")) }
        if let p = environment["GLANCE_CONTROL_CONFIG"], !p.isEmpty { list.append(URL(fileURLWithPath: (p as NSString).expandingTildeInPath)) }
        #if os(Linux)
        list.append(URL(fileURLWithPath: "/run/user/\(getuid())"))
        if let r = environment["XDG_RUNTIME_DIR"], !r.isEmpty { list.append(URL(fileURLWithPath: r)) }
        list += ["/run/docker.sock", "/var/run/docker.sock", "/run/podman/podman.sock"].map { URL(fileURLWithPath: $0) }
        #endif
        return list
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
