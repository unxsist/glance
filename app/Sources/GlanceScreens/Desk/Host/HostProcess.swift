import Foundation

#if os(Windows)
import GlanceCore
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Runs host commands with `posix_spawn`, in their own process group, with
/// a timeout that kills the whole group.
///
/// Foundation's `Process` is not used: on Linux it learns of the exit
/// through a descriptor the child's own children inherit, so `xdg-open`
/// (which leaves a browser running) would never be seen to finish. Here a
/// thread waits on the pid, and the output pipes are drained only until the
/// program itself has exited.
public struct HostProcess: HostRunner {
    /// Bytes kept of stdout and of stderr.
    public static let outputLimit = 64 * 1024
    /// How long a detached program must survive to count as started.
    public static let detachGrace = 0.4

    public init() {}

    public func run(_ command: HostCommand, timeout: TimeInterval) async -> HostResult {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: HostProcess.runBlocking(command, timeout: timeout))
            }
        }
    }

    /// The same, blocking the calling thread.
    public static func runBlocking(_ command: HostCommand, timeout: TimeInterval) -> HostResult {
        guard let path = HostSearchPath.find(command.executable) else {
            return HostResult(status: nil, launchError: "not installed: \(command.executable)")
        }
        let directory = command.directory.map { ($0 as NSString).expandingTildeInPath }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        var env = ProcessInfo.processInfo.environment
        #if os(Windows)
        // Windows names it `Path`; one entry, whatever its case.
        for key in env.keys where key.uppercased() == "PATH" { env[key] = nil }
        #endif
        env["PATH"] = HostSearchPath.variable
        for (k, v) in command.environment { env[k] = v }
        #if os(Windows)
        return runWindows(command, path: path, environment: env, directory: directory, timeout: timeout)
        #else

        var spawned: Spawned
        do {
            spawned = try Spawned(path: path, arguments: command.arguments, environment: env, directory: directory, pipes: !command.detached)
        } catch {
            return HostResult(status: nil, launchError: "\(error)")
        }
        if command.detached { return spawned.detach() }
        if let input = command.input {
            let bytes = Array(input.utf8)
            _ = bytes.withUnsafeBytes { write(spawned.stdin, $0.baseAddress, $0.count) }
        }
        close(spawned.stdin)
        return spawned.collect(timeout: timeout)
        #endif
    }

    #if os(Windows)
    /// The Windows run: a job object stands in for the process group.
    static func runWindows(_ command: HostCommand, path: String, environment: [String: String], directory: String,
                           timeout: TimeInterval) -> HostResult {
        let process: WindowsProcess
        do {
            // A detached program (an app, a browser) shows its window and
            // stays out of our job, so it outlives Glance.
            process = try WindowsProcess(executable: path, arguments: command.arguments, environment: environment,
                                         directory: directory, pipes: !command.detached, ownJob: !command.detached,
                                         hideWindow: !command.detached)
        } catch {
            return HostResult(status: nil, launchError: "\(error)")
        }
        if command.detached {
            if let code = process.wait(milliseconds: DWORD(HostProcess.detachGrace * 1000)) { return HostResult(status: code) }
            return HostResult(status: 0)
        }
        if let input = command.input { process.write(Array(input.utf8)) }
        process.closeStdin()

        var out = [UInt8](), err = [UInt8]()
        func drain() {
            if let h = process.stdout, let bytes = WindowsProcess.readAvailable(h), out.count < outputLimit {
                out += bytes.prefix(outputLimit - out.count)
            }
            if let h = process.stderr, let bytes = WindowsProcess.readAvailable(h), err.count < outputLimit {
                err += bytes.prefix(outputLimit - err.count)
            }
        }
        // Read until the program itself has exited, not until end of file:
        // something it started may hold the pipes open.
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while true {
            drain()
            if let code = process.wait(milliseconds: 10) {
                drain()
                if timedOut { return HostResult(status: nil, output: Spawned.text(out), error: Spawned.text(err), timedOut: true) }
                return HostResult(status: code, output: Spawned.text(out), error: Spawned.text(err))
            }
            if !timedOut, Date() >= deadline {
                timedOut = true
                process.terminate()
            }
        }
    }
    #endif
}

#if os(Windows)
private enum Spawned {
    static func text(_ bytes: [UInt8]) -> String {
        String(decoding: bytes, as: UTF8.self)
    }
}
#else
/// One spawned child and our ends of its pipes.
private struct Spawned {
    let pid: pid_t
    var stdin: Int32 = -1
    var stdout: Int32 = -1
    var stderr: Int32 = -1

    struct SpawnError: Error, CustomStringConvertible { var description: String }

    private static let spawnLock = NSLock()

    init(path: String, arguments: [String], environment: [String: String], directory: String, pipes: Bool) throws {
        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        // Serialised and close-on-exec, so a command started at the same
        // moment (or a widget) never inherits another's pipe ends.
        Spawned.spawnLock.lock()
        defer { Spawned.spawnLock.unlock() }
        if pipes {
            guard pipe(&inPipe) == 0, pipe(&outPipe) == 0, pipe(&errPipe) == 0 else {
                for fd in inPipe + outPipe + errPipe where fd >= 0 { close(fd) }
                throw SpawnError(description: "pipe: \(String(cString: strerror(errno)))")
            }
            for fd in inPipe + outPipe + errPipe { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        }

        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attr = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attr)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attr)
        }
        if pipes {
            posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
            posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
            posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
            for fd in [inPipe[0], outPipe[1], errPipe[1]] where fd > 2 { posix_spawn_file_actions_addclose(&actions, fd) }
        } else {
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        var flags = Int32(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)
        #if canImport(Darwin)
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        for fd: Int32 in 0...2 { posix_spawn_file_actions_addinherit_np(&actions, fd) }
        #endif
        posix_spawnattr_setflags(&attr, Int16(truncatingIfNeeded: flags))
        posix_spawnattr_setpgroup(&attr, 0)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attr, &none)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for sig in [SIGPIPE, SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGCHLD] { sigaddset(&defaults, sig) }
        posix_spawnattr_setsigdefault(&attr, &defaults)

        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for p in argv { free(p) }
            for p in envp { free(p) }
        }
        var child: pid_t = 0
        let rc = posix_spawn(&child, path, &actions, &attr, argv, envp)
        if pipes {
            close(inPipe[0])
            close(outPipe[1])
            close(errPipe[1])
        }
        guard rc == 0 else {
            if pipes { for fd in [inPipe[1], outPipe[0], errPipe[0]] { close(fd) } }
            throw SpawnError(description: "\((path as NSString).lastPathComponent): \(String(cString: strerror(rc)))")
        }
        pid = child
        if pipes {
            stdin = inPipe[1]
            stdout = outPipe[0]
            stderr = errPipe[0]
        }
    }

    /// The exit status, decoded from `waitpid`'s word.
    static func decode(_ status: Int32) -> Int32? {
        (status & 0x7F) == 0 ? (status >> 8) & 0xFF : nil
    }

    /// Detached: success if it is still running after a short grace period
    /// (or exited 0, as `open` and `xdg-open` do); a thread reaps it later.
    func detach() -> HostResult {
        let deadline = Date().addingTimeInterval(HostProcess.detachGrace)
        var status: Int32 = 0
        while Date() < deadline {
            let r = waitpid(pid, &status, WNOHANG)
            if r == pid {
                let code = Spawned.decode(status)
                return HostResult(status: code)
            }
            if r < 0, errno != EINTR { return HostResult(status: 0) }
            usleep(20_000)
        }
        let pid = self.pid
        Thread.detachNewThread {
            var s: Int32 = 0
            while waitpid(pid, &s, 0) < 0, errno == EINTR {}
        }
        return HostResult(status: 0)
    }

    /// Reads stdout and stderr until the program exits (not until EOF:
    /// a grandchild may hold the pipes open), killing the process group at
    /// the deadline.
    func collect(timeout: TimeInterval) -> HostResult {
        let exitBox = ExitBox()
        let pid = self.pid
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 {
                if errno != EINTR {
                    status = -1
                    break
                }
            }
            exitBox.set(status)
        }
        _ = fcntl(stdout, F_SETFL, fcntl(stdout, F_GETFL) | O_NONBLOCK)
        _ = fcntl(stderr, F_SETFL, fcntl(stderr, F_GETFL) | O_NONBLOCK)
        var out = [UInt8](), err = [UInt8]()
        var open: [Int32] = [stdout, stderr]
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        var killedAt: Date?
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)

        func drain(_ fd: Int32) -> Bool {
            while true {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    if fd == stdout {
                        if out.count < HostProcess.outputLimit { out += buffer[0..<min(n, HostProcess.outputLimit - out.count)] }
                    } else if err.count < HostProcess.outputLimit {
                        err += buffer[0..<min(n, HostProcess.outputLimit - err.count)]
                    }
                    continue
                }
                if n == 0 { return false }  // EOF
                if errno == EINTR { continue }
                return true  // EAGAIN: still open
            }
        }

        while true {
            if let status = exitBox.status {
                // Pick up what is already in the pipes, then stop listening.
                for fd in open { _ = drain(fd) }
                for fd in [stdout, stderr] { close(fd) }
                if timedOut { return HostResult(status: nil, output: Spawned.text(out), error: Spawned.text(err), timedOut: true) }
                return HostResult(status: status < 0 ? nil : Spawned.decode(status), output: Spawned.text(out), error: Spawned.text(err))
            }
            if !timedOut, Date() >= deadline {
                timedOut = true
                killedAt = Date()
                _ = killpg(pid, SIGTERM)
            }
            if let killedAt, Date().timeIntervalSince(killedAt) > 1 {
                _ = killpg(pid, SIGKILL)
            }
            if open.isEmpty {
                usleep(10_000)
                continue
            }
            var fds = open.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            _ = poll(&fds, nfds_t(fds.count), 50)
            for p in fds where p.revents != 0 {
                if !drain(p.fd) { open.removeAll { $0 == p.fd } }
            }
        }
    }

    static func text(_ bytes: [UInt8]) -> String {
        String(decoding: bytes, as: UTF8.self)
    }
}

private final class ExitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int32?

    var status: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ status: Int32) {
        lock.lock()
        value = status
        lock.unlock()
    }
}
#endif
