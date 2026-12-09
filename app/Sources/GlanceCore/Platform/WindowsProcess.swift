import Foundation

/// How a Windows command line is put together. Plain rules, kept apart from
/// the system calls so they are tested on every system.
public enum WindowsCommandLine {
    /// One argument as the Microsoft C runtime (and `CommandLineToArgvW`)
    /// splits it back: quoted when it has white space or a quote, with
    /// backslashes doubled only where they precede a quote.
    public static func quote(_ argument: String) -> String {
        if !argument.isEmpty, !argument.contains(where: { " \t\n\u{0B}\"".contains($0) }) { return argument }
        var out = "\""
        var backslashes = 0
        for ch in argument {
            if ch == "\\" {
                backslashes += 1
                continue
            }
            if ch == "\"" {
                out += String(repeating: "\\", count: backslashes * 2 + 1) + "\""
            } else {
                out += String(repeating: "\\", count: backslashes) + String(ch)
            }
            backslashes = 0
        }
        out += String(repeating: "\\", count: backslashes * 2) + "\""
        return out
    }

    /// Characters cmd.exe acts on even inside quotes, or that end a quote.
    static let batchUnsafe = CharacterSet(charactersIn: "\"%^&|<>!\r\n\0")

    /// True for `.bat` and `.cmd` files, which only cmd.exe can run.
    public static func isBatchFile(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.hasSuffix(".bat") || lower.hasSuffix(".cmd")
    }

    /// True when `path` is cmd.exe itself.
    public static func isCommandInterpreter(_ path: String) -> Bool {
        HostPaths.lastComponent(path).lowercased() == "cmd.exe"
    }

    public struct Refused: Error, CustomStringConvertible {
        public var description: String
    }

    /// The application to start and its command line.
    ///
    /// - `cmd.exe /d /s /c <script>` (what `HostCommand.shell` makes on
    ///   Windows) passes the script to cmd.exe as written: it is shell code
    ///   by intent.
    /// - A batch file runs as `cmd.exe /d /s /c ""file" "arg" ..."`. cmd.exe
    ///   does not follow the C runtime's quoting, so an argument with a
    ///   character it acts on (`" % ^ & | < > !`) is refused rather than
    ///   passed on half-escaped.
    /// - Anything else gets C runtime quoting.
    public static func build(executable: String, arguments: [String], commandInterpreter: String) throws -> (application: String, commandLine: String) {
        if isCommandInterpreter(executable), arguments.count == 4, arguments[0].lowercased() == "/d",
           arguments[1].lowercased() == "/s", arguments[2].lowercased() == "/c" {
            return (executable, "\(quote(executable)) /d /s /c \"\(arguments[3])\"")
        }
        if isBatchFile(executable) {
            for word in [executable] + arguments where word.unicodeScalars.contains(where: batchUnsafe.contains) {
                throw Refused(description: "\(HostPaths.lastComponent(executable)) is a batch file, and cmd.exe would read \"\(word)\" as commands; pass it to a program instead")
            }
            let inner = ([executable] + arguments).map { "\"\($0)\"" }.joined(separator: " ")
            return (commandInterpreter, "\(quote(commandInterpreter)) /d /s /c \"\(inner)\"")
        }
        return (executable, ([executable] + arguments).map(quote).joined(separator: " "))
    }

    /// A Unicode environment block: `name=value` strings sorted by name
    /// without regard to case (as Windows keeps them), each NUL-terminated,
    /// and one more NUL. Names that differ only in case (`Path`, `PATH`)
    /// collapse to the last one given in `overrides`, else in `base`.
    public static func environmentBlock(_ base: [String: String], overrides: [String: String] = [:]) -> [UInt16] {
        var merged: [String: (name: String, value: String)] = [:]
        for (k, v) in base { merged[k.uppercased()] = (k, v) }
        for (k, v) in overrides { merged[k.uppercased()] = (k, v) }
        var block: [UInt16] = []
        for key in merged.keys.sorted() {
            let entry = merged[key]!
            // `=C:` style entries carry the per-drive current folders.
            guard !entry.name.isEmpty, !entry.name.dropFirst().contains("=") else { continue }
            block += Array("\(entry.name)=\(entry.value)".utf16) + [0]
        }
        if block.isEmpty { block.append(0) }
        block.append(0)
        return block
    }
}

#if os(Windows)
import WinSDK

/// A program started with `CreateProcessW`, inside a job object of its own
/// so that ending it ends everything it started (the Windows counterpart of
/// a process group), with pipes for stdin, stdout and stderr when asked.
///
/// Only the child's three pipe ends are inherited (`PROC_THREAD_ATTRIBUTE_
/// HANDLE_LIST`), so two programs started at the same moment never hold each
/// other's pipes open.
public final class WindowsProcess: @unchecked Sendable {
    public let pid: Int32
    /// Our ends: write to `stdin`, read `stdout` and `stderr`. Nil without pipes.
    public private(set) var stdin: HANDLE?
    public private(set) var stdout: HANDLE?
    public private(set) var stderr: HANDLE?
    private let process: HANDLE
    private let job: HANDLE?
    private let lock = NSLock()
    private var terminated = false

    public struct SpawnError: Error, CustomStringConvertible {
        public var description: String
    }

    private static let spawnLock = NSLock()

    /// Starts `executable` (a full path) with `arguments`.
    /// - Parameters:
    ///   - environment: the whole environment of the child.
    ///   - pipes: false gives the child `NUL` for all three.
    ///   - ownJob: false leaves it outside any job of ours, for programs that
    ///     should outlive Glance (an app, a browser).
    public init(executable: String, arguments: [String], environment: [String: String], directory: String,
                pipes: Bool = true, ownJob: Bool = true, hideWindow: Bool = true) throws {
        let comspec = environment.first { $0.key.uppercased() == "COMSPEC" }?.value ?? "C:\\Windows\\System32\\cmd.exe"
        let (application, line) = try WindowsCommandLine.build(executable: executable, arguments: arguments, commandInterpreter: comspec)

        WindowsProcess.spawnLock.lock()
        defer { WindowsProcess.spawnLock.unlock() }

        var inherit = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: nil, bInheritHandle: true)
        var childEnds: [HANDLE?] = []
        var ourEnds: [HANDLE?] = []
        func closeAll() { for h in childEnds + ourEnds { if let h { CloseHandle(h) } } }

        if pipes {
            for direction in 0..<3 {
                var read: HANDLE?, write: HANDLE?
                guard CreatePipe(&read, &write, &inherit, 0) else {
                    let why = Win32.lastErrorText()
                    closeAll()
                    throw SpawnError(description: "pipe: \(why)")
                }
                // stdin: the child reads; stdout and stderr: the child writes.
                let (child, ours) = direction == 0 ? (read, write) : (write, read)
                SetHandleInformation(ours, DWORD(HANDLE_FLAG_INHERIT), 0)
                childEnds.append(child)
                ourEnds.append(ours)
            }
        } else {
            for direction in 0..<3 {
                let access = direction == 0 ? DWORD(GENERIC_READ) : DWORD(GENERIC_WRITE)
                let nul = Win32.withWide("NUL") {
                    CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &inherit, DWORD(OPEN_EXISTING), 0, nil)
                }
                guard let nul, nul != Win32.invalidHandle else {
                    let why = Win32.lastErrorText()
                    closeAll()
                    throw SpawnError(description: "NUL: \(why)")
                }
                childEnds.append(nul)
            }
        }

        // Inherit exactly the child's three handles.
        var attributeSize: SIZE_T = 0
        _ = InitializeProcThreadAttributeList(nil, 1, 0, &attributeSize)
        let attributes = UnsafeMutableRawPointer.allocate(byteCount: Int(attributeSize), alignment: 16)
        defer { attributes.deallocate() }
        let list: LPPROC_THREAD_ATTRIBUTE_LIST = OpaquePointer(attributes)
        guard InitializeProcThreadAttributeList(list, 1, 0, &attributeSize) else {
            let why = Win32.lastErrorText()
            closeAll()
            throw SpawnError(description: "attributes: \(why)")
        }
        defer { DeleteProcThreadAttributeList(list) }
        let handleList = UnsafeMutablePointer<HANDLE?>.allocate(capacity: 3)
        defer { handleList.deallocate() }
        for i in 0..<3 { handleList[i] = childEnds[i] }
        // PROC_THREAD_ATTRIBUTE_HANDLE_LIST, a macro Swift does not import.
        let handleListAttribute = DWORD_PTR(0x0002_0002)
        guard UpdateProcThreadAttribute(list, 0, handleListAttribute, handleList, SIZE_T(3 * MemoryLayout<HANDLE?>.size), nil, nil) else {
            let why = Win32.lastErrorText()
            closeAll()
            throw SpawnError(description: "attributes: \(why)")
        }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES) | (hideWindow ? DWORD(STARTF_USESHOWWINDOW) : 0)
        startup.StartupInfo.wShowWindow = WORD(SW_HIDE)
        startup.StartupInfo.hStdInput = childEnds[0]
        startup.StartupInfo.hStdOutput = childEnds[1]
        startup.StartupInfo.hStdError = childEnds[2]
        startup.lpAttributeList = list

        var flags = DWORD(CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT)
        if hideWindow { flags |= DWORD(CREATE_NO_WINDOW) }
        if !ownJob { flags |= DWORD(CREATE_NEW_PROCESS_GROUP) }
        var environmentBlock = WindowsCommandLine.environmentBlock(environment)
        var info = PROCESS_INFORMATION()
        func create(_ flags: DWORD) -> Bool {
            var commandLine = Array(line.utf16) + [0]
            return Win32.withWide(application) { app in
                Win32.withWide(directory) { dir in
                    environmentBlock.withUnsafeMutableBytes { env in
                        CreateProcessW(app, &commandLine, nil, nil, true, flags, env.baseAddress, dir, &startup.StartupInfo, &info)
                    }
                }
            }
        }
        var created: Bool
        if ownJob {
            created = create(flags)
        } else {
            // Out of the job Glance itself may run in (a terminal's, a
            // service manager's, a CI runner's), so the program outlives
            // Glance. A job that forbids breaking away refuses with "access
            // denied"; the program then starts inside it, as any child would.
            created = create(flags | DWORD(CREATE_BREAKAWAY_FROM_JOB))
            if !created, GetLastError() == DWORD(ERROR_ACCESS_DENIED) { created = create(flags) }
        }
        // The child's ends are the child's now.
        for h in childEnds { if let h { CloseHandle(h) } }
        childEnds = []
        guard created, let processHandle = info.hProcess else {
            let why = Win32.lastErrorText()
            closeAll()
            throw SpawnError(description: "\(HostPaths.lastComponent(executable)): \(why)")
        }

        var jobHandle: HANDLE?
        if ownJob, let j = CreateJobObjectW(nil, nil) {
            if AssignProcessToJobObject(j, processHandle) { jobHandle = j } else { CloseHandle(j) }
        }
        ResumeThread(info.hThread)
        CloseHandle(info.hThread)

        pid = Int32(bitPattern: info.dwProcessId)
        process = processHandle
        job = jobHandle
        if pipes {
            stdin = ourEnds[0]
            stdout = ourEnds[1]
            stderr = ourEnds[2]
        }
    }

    deinit {
        closeStdin()
        for h in [stdout, stderr] { if let h { CloseHandle(h) } }
        if let job { CloseHandle(job) }
        CloseHandle(process)
    }

    /// Hands our three pipe ends to the caller, who closes them from then on.
    public func takePipes() -> (stdin: HANDLE?, stdout: HANDLE?, stderr: HANDLE?) {
        lock.lock()
        defer { lock.unlock() }
        let ends = (stdin, stdout, stderr)
        (stdin, stdout, stderr) = (nil, nil, nil)
        return ends
    }

    /// Closes our end of stdin, so the child reads end-of-file.
    public func closeStdin() {
        lock.lock()
        let h = stdin
        stdin = nil
        lock.unlock()
        if let h { CloseHandle(h) }
    }

    /// Writes to the child's stdin; false when it no longer reads.
    @discardableResult
    public func write(_ bytes: [UInt8]) -> Bool {
        lock.lock()
        let h = stdin
        lock.unlock()
        guard let h else { return false }
        var offset = 0
        while offset < bytes.count {
            var written: DWORD = 0
            let ok = bytes.withUnsafeBytes { WriteFile(h, $0.baseAddress! + offset, DWORD(bytes.count - offset), &written, nil) }
            guard ok, written > 0 else { return false }
            offset += Int(written)
        }
        return true
    }

    /// Waits up to `milliseconds` for the program to end; its exit code if it did.
    public func wait(milliseconds: DWORD) -> Int32? {
        guard WaitForSingleObject(process, milliseconds) == WAIT_OBJECT_0 else { return nil }
        var code: DWORD = 0
        return GetExitCodeProcess(process, &code) ? Int32(bitPattern: code) : -1
    }

    /// True once `terminate` ended it.
    public var wasTerminated: Bool { lock.withLock { terminated } }

    /// Ends the program and everything it started.
    public func terminate() {
        lock.withLock { terminated = true }
        if let job {
            TerminateJobObject(job, 1)
        } else {
            TerminateProcess(process, 1)
        }
    }

    /// Bytes waiting in one of our pipes, read without blocking. Nil at the
    /// end of the stream (the child and everything it started closed it).
    public static func readAvailable(_ pipe: HANDLE, limit: Int = 64 * 1024) -> [UInt8]? {
        var available: DWORD = 0
        guard PeekNamedPipe(pipe, nil, 0, nil, &available, nil) else { return nil }
        guard available > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: min(Int(available), limit))
        var got: DWORD = 0
        let ok = buffer.withUnsafeMutableBytes { ReadFile(pipe, $0.baseAddress, DWORD($0.count), &got, nil) }
        guard ok else { return nil }
        return Array(buffer[0..<Int(got)])
    }
}
#endif
