#if os(Windows)
import CGlanceWin
import Foundation
import GlanceCore
import GlanceScreens
import WinSDK

/// `glanced confine`: the Windows sandbox, which `WidgetSandbox.wrap` puts
/// in front of a command the way `bwrap` and `sandbox-exec` are elsewhere.
///
/// The command runs with the user's token lowered to low integrity and
/// stripped of its privileges, inside a job object:
///
/// - It reads what the user can read (files without a label are medium
///   integrity, readable from low) and uses the network.
/// - It writes only where a folder is labelled low: the folders given with
///   `--write` and a private temp folder made for the run (removed after).
/// - `--hide` paths get a medium label that also refuses reading from low
///   (Glance's own config with the control token). In a folder that holds
///   a folder the command must use, everything else is hidden, and so is
///   whatever is added to it later.
/// - `--protect` files keep a medium label in a writable folder (the
///   agent's `./try`), and that folder denies "delete child", so they
///   cannot be changed, replaced, renamed or deleted. What a shell would
///   run in their place (`try.exe` beside `try.cmd`) is removed before and
///   after the run.
/// - It cannot open other processes, send input to their windows, or use
///   the clipboard; nothing it starts outlives it (the job ends with it, and
///   with the program that started `confine`); memory, processes and CPU
///   share are limited.
public enum WindowsConfine {
    public struct Options: Equatable {
        public var writable: [String] = []
        public var readable: [String] = []
        public var hidden: [String] = []
        public var protected: [String] = []
        public var memoryMB = 2048
        public var cpuPercent = 50
        public var processes = 64
        public var command: [String] = []
    }

    public struct UsageError: Error, Equatable {
        public let message: String
        init(_ message: String) { self.message = message }
    }

    /// Reads `[--write DIR] [--read DIR] [--hide PATH] [--protect FILE]
    /// [--memory MB] [--cpu PERCENT] [--processes N] -- PROGRAM ARGS...`.
    public static func parse(_ arguments: [String]) -> Result<Options, UsageError> {
        var o = Options()
        var i = 0
        func value() -> String? {
            guard i + 1 < arguments.count else { return nil }
            i += 1
            return arguments[i]
        }
        while i < arguments.count {
            let a = arguments[i]
            if a == "--" {
                o.command = Array(arguments[(i + 1)...])
                break
            }
            guard let v = value() else { return .failure(UsageError("\(a) needs a value")) }
            switch a {
            case "--write": o.writable.append(v)
            case "--read": o.readable.append(v)
            case "--hide": o.hidden.append(v)
            case "--protect": o.protected.append(v)
            case "--memory": guard let n = Int(v), n > 0 else { return .failure(UsageError("--memory takes megabytes")) }; o.memoryMB = n
            case "--cpu": guard let n = Int(v), (1...100).contains(n) else { return .failure(UsageError("--cpu takes a percentage")) }; o.cpuPercent = n
            case "--processes": guard let n = Int(v), n > 0 else { return .failure(UsageError("--processes takes a number")) }; o.processes = n
            default: return .failure(UsageError("unknown option \(a)"))
            }
            i += 1
        }
        if o.command.isEmpty { return .failure(UsageError("confine needs a command after --")) }
        return .success(o)
    }

    /// Runs `confine` and returns the command's exit code.
    public static func run(_ arguments: [String]) -> Int32 {
        let options: Options
        switch parse(arguments) {
        case .success(let o): options = o
        case .failure(let why):
            FileHandle.standardError.write(Data("glanced confine: \(why.message)\n".utf8))
            return 2
        }
        var command = options.command
        let name = command.removeFirst()
        // A bare name is looked up on the PATH, as a shell would; cmd.exe
        // misreads its own path when it has forward slashes.
        let program = (HostSearchPath.find(name) ?? name).replacingOccurrences(of: "/", with: "\\")
        if let runtime = posixRuntime(of: program) {
            return fail("\(HostPaths.lastComponent(program)) is a Git Bash (\(runtime)) program, which cannot run in the sandbox: "
                        + "it would share Git Bash's memory with the programs you run yourself. Use a Windows program, PowerShell or node instead.")
        }
        let fm = FileManager.default
        removeStaleTempFolders()
        // A private temp folder, labelled low so the command can use it.
        let temp = fm.temporaryDirectory.appendingPathComponent("glance-sandbox-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let tempPath = temp.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? temp.path
        let open = options.writable + options.readable + [tempPath]
        // 1. Hide first: what is relabelled after this keeps its own label.
        for path in options.hidden { hide(path, keepingOpen: open) }
        // 2. Readable folders under a hidden one stay readable.
        for dir in options.readable where exists(dir) { label(dir, low: false, policy: 1, inherit: 1) }
        // 3. Writable folders and the temp folder take low integrity.
        for dir in options.writable + [tempPath] where exists(dir) {
            let r = label(dir, low: true, policy: 1, inherit: 1)
            if r != 0 { return fail("cannot make \(dir) writable for the sandbox: \(Win32.errorText(DWORD(r)))") }
        }
        // 4. Protected files keep medium integrity inside a writable folder,
        //    and the folder does not let them be deleted through it.
        for file in options.protected where exists(file) {
            var r = label(file, low: false, policy: 1, inherit: 0)
            if r == 0 { r = Win32.withWide((file as NSString).deletingLastPathComponent) { glance_deny_delete_child($0) } }
            if r != 0 { return fail("cannot protect \(file): \(Win32.errorText(DWORD(r)))") }
        }
        removeLookalikes(of: options.protected)
        defer { removeLookalikes(of: options.protected) }

        var environment = ProcessInfo.processInfo.environment
        environment["TEMP"] = tempPath
        environment["TMP"] = tempPath
        if let first = options.writable.first { environment["DENO_DIR"] = first + "\\.cache\\deno" }
        for (k, v) in environment where ["TEMP", "TMP", "DENO_DIR"].contains(k) { _ = Win32.withWide(k) { name in Win32.withWide(v) { SetEnvironmentVariableW(name, $0) } } }

        let comspec = environment.first { $0.key.uppercased() == "COMSPEC" }?.value ?? "C:\\Windows\\System32\\cmd.exe"
        let built: (application: String, commandLine: String)
        do {
            built = try WindowsCommandLine.build(executable: program, arguments: command, commandInterpreter: comspec)
        } catch {
            return fail("\(error)")
        }
        var limits = glance_confine_limits(memory_bytes: UInt64(options.memoryMB) << 20, cpu_percent: Int32(options.cpuPercent),
                                           max_processes: Int32(options.processes))
        var code: DWORD = 0
        var error = [CChar](repeating: 0, count: 512)
        let parent = Win32.processEntry(Win32.currentProcess)?.parent ?? 0
        let directory = fm.currentDirectoryPath
        let result = Win32.withWide(built.application) { app in
            Win32.withWide(built.commandLine) { line in
                Win32.withWide(directory) { dir in
                    glance_confine_run(app, line, dir, &limits, DWORD(bitPattern: parent), &code, &error, Int32(error.count))
                }
            }
        }
        if result < 0 { return fail(String(cString: error)) }
        if result > 0 { return 1 }
        return Int32(bitPattern: UInt32(code))
    }

    /// The POSIX layer a program runs on (`msys-2.0.dll`, Git Bash's, or
    /// Cygwin's), found beside it, or for Git's `bin\sh.exe` and
    /// `bin\bash.exe` launchers in the `usr\bin` they start. (Git's own
    /// `git.exe` is a Windows program.)
    /// Those runtimes keep their state in shared memory open to every
    /// process of the user, which a sandbox at low integrity could create
    /// first and so tamper with.
    static func posixRuntime(of program: String) -> String? {
        let folder = (program as NSString).deletingLastPathComponent
        var places = [folder]
        if ["sh.exe", "bash.exe"].contains(HostPaths.lastComponent(program).lowercased()) {
            places.append(((folder as NSString).deletingLastPathComponent as NSString).appendingPathComponent("usr\\bin"))
        }
        for place in places {
            for dll in ["msys-2.0.dll", "cygwin1.dll"] where FileManager.default.fileExists(atPath: (place as NSString).appendingPathComponent(dll)) {
                return dll.hasPrefix("msys") ? "MSYS" : "Cygwin"
            }
        }
        return nil
    }

    /// Removes what sits beside a protected file under its name with
    /// another extension that PowerShell or cmd would run first (`try.exe`
    /// or `try.bat` before `try.cmd`), before and after each run, so a
    /// command cannot leave one for an agent to run outside the sandbox.
    /// A link is removed itself, never what it points to; a folder only
    /// when empty. What cannot be removed is named on stderr.
    static func removeLookalikes(of protected: [String]) {
        let environment = ProcessInfo.processInfo.environment
        let pathext = environment.first { $0.key.uppercased() == "PATHEXT" }?.value ?? ".COM;.EXE;.BAT;.CMD;.VBS;.VBE;.JS;.JSE;.WSF;.WSH;.MSC"
        let runnable = Set(["ps1"] + pathext.split(separator: ";").map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        let keep = Set(protected.map(normalized))
        var folders: [String: Set<String>] = [:]
        for file in protected {
            let stem = (HostPaths.lastComponent(file) as NSString).deletingPathExtension.lowercased()
            folders[(file as NSString).deletingLastPathComponent, default: []].insert(stem)
        }
        for (folder, stems) in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let lower = name.lowercased() as NSString
                guard stems.contains(lower.deletingPathExtension), runnable.contains(lower.pathExtension) else { continue }
                let path = (folder as NSString).appendingPathComponent(name).replacingOccurrences(of: "/", with: "\\")
                if keep.contains(normalized(path)) { continue }
                let removed: Bool = Win32.withWide(path) { p in
                    let attributes = GetFileAttributesW(p)
                    if attributes == DWORD.max { return true }
                    let isLink = attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
                    if !isLink { SetFileAttributesW(p, DWORD(FILE_ATTRIBUTE_NORMAL)) }
                    return attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 ? RemoveDirectoryW(p) : DeleteFileW(p)
                }
                if !removed {
                    FileHandle.standardError.write(Data("glanced confine: could not remove \(path), which PowerShell and cmd would run for ./\(lower.deletingPathExtension): \(Win32.lastErrorText())\n".utf8))
                }
            }
        }
    }

    /// Temp folders of runs that were killed before they could clean up.
    static func removeStaleTempFolders() {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory
        let old = Date().addingTimeInterval(-12 * 3600)
        for name in (try? fm.contentsOfDirectory(atPath: temp.path)) ?? [] where name.hasPrefix("glance-sandbox-") {
            let url = temp.appendingPathComponent(name)
            if let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, modified < old {
                try? fm.removeItem(at: url)
            }
        }
    }

    static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("glanced confine: \(message)\n".utf8))
        return 126
    }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Sets a label; `policy` 1 no-write-up, 3 no-write-up and no-read-up.
    /// `inherit` 0 this only, 1 this and its contents, 2 its contents (the
    /// folder itself stays readable).
    @discardableResult
    static func label(_ path: String, low: Bool, policy: Int32, inherit: Int32) -> Int32 {
        Win32.withWide(path) { glance_set_label($0, low ? 0 : 1, policy, inherit) }
    }

    /// Hides `path` from low integrity. When a folder that must stay open
    /// is inside it, the folders on the way stay readable themselves (tools
    /// look up the tree for their config files) while what is in them is
    /// hidden: the entries there now one by one, and what is added later by
    /// inheritance.
    static func hide(_ path: String, keepingOpen open: [String]) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return }
        let key = normalized(path)
        let inside = open.map(normalized).filter { $0 == key || $0.hasPrefix(key + "\\") }
        guard isDir.boolValue, !inside.isEmpty else {
            label(path, low: false, policy: 3, inherit: isDir.boolValue ? 1 : 0)
            return
        }
        // The open folder itself is labelled by the caller.
        if inside.contains(key) { return }
        label(path, low: false, policy: 3, inherit: 2)
        for name in (try? fm.contentsOfDirectory(atPath: path)) ?? [] {
            let child = (path as NSString).appendingPathComponent(name)
            let childKey = normalized(child)
            if inside.contains(where: { $0 == childKey || $0.hasPrefix(childKey + "\\") }) {
                hide(child, keepingOpen: open)
            } else {
                var childIsDir: ObjCBool = false
                fm.fileExists(atPath: child, isDirectory: &childIsDir)
                label(child, low: false, policy: 3, inherit: childIsDir.boolValue ? 1 : 0)
            }
        }
    }

    /// For comparing paths: backslashes, no trailing one, lowercase.
    static func normalized(_ path: String) -> String {
        var p = path.replacingOccurrences(of: "/", with: "\\").lowercased()
        while p.count > 3, p.hasSuffix("\\") { p.removeLast() }
        return p
    }
}
#endif
