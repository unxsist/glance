#if !os(Windows)
import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A child process in its own process group, with pipes for stdin, stdout
/// and stderr. Foundation's `Process` is not used because on Linux it learns
/// of the exit through a descriptor the child's own children inherit: a
/// script that leaves `sleep` running behind would never be seen to exit.
/// Here a thread waits on the pid, and `kill` signals the whole group, so
/// grandchildren go too.
final class ChildProcess: @unchecked Sendable {
    let pid: pid_t
    /// Our ends: write to `stdin`, read `stdout` and `stderr`.
    let stdin: Int32
    let stdout: Int32
    let stderr: Int32

    enum Exit: Equatable, Sendable {
        case exited(Int32)
        case signalled(Int32)
    }

    struct SpawnError: Error, CustomStringConvertible {
        var description: String
    }

    private let lock = NSLock()
    private var exit: Exit?
    private static let spawnLock = NSLock()

    /// Starts `executable` with `arguments` (not including argv[0]).
    /// `onExit` runs on a background thread once the process has ended.
    init(executable: String, arguments: [String], environment: [String: String], directory: String,
         onExit: @escaping @Sendable (Exit) -> Void) throws {
        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        // Spawns are serialised and every pipe end is close-on-exec, so a
        // widget started at the same moment cannot inherit another's pipes
        // (it would hold that widget's stdout open). The child's ends lose
        // the flag when they are dup'ed to 0, 1 and 2.
        ChildProcess.spawnLock.lock()
        defer { ChildProcess.spawnLock.unlock() }
        let made = pipe(&inPipe) == 0 && pipe(&outPipe) == 0 && pipe(&errPipe) == 0
        for fd in inPipe + outPipe + errPipe where fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        guard made else {
            throw SpawnError(description: "pipe: \(String(cString: strerror(errno)))")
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
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        for fd in [inPipe[0], outPipe[1], errPipe[1]] where fd > 2 { posix_spawn_file_actions_addclose(&actions, fd) }
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        // A new process group, no blocked signals, and default handlers for
        // the signals the engine ignores (SIGPIPE) or that a GUI may block.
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

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for p in argv { free(p) }
            for p in envp { free(p) }
        }
        var child: pid_t = 0
        let rc = posix_spawn(&child, executable, &actions, &attr, argv, envp)
        // The child's ends are the child's now.
        close(inPipe[0])
        close(outPipe[1])
        close(errPipe[1])
        guard rc == 0 else {
            close(inPipe[1])
            close(outPipe[0])
            close(errPipe[0])
            throw SpawnError(description: "\(executable): \(String(cString: strerror(rc)))")
        }
        pid = child
        stdin = inPipe[1]
        stdout = outPipe[0]
        stderr = errPipe[0]

        let waiter = Thread { [pid = child, weak self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 {
                if errno != EINTR {
                    status = -1
                    break
                }
            }
            // WIFEXITED / WEXITSTATUS / WTERMSIG, which Swift does not import as functions.
            let result: Exit = (status & 0x7F) == 0 ? .exited((status >> 8) & 0xFF) : .signalled(status & 0x7F)
            self?.finished(result)
            onExit(result)
        }
        waiter.name = "glance.widget.wait"
        waiter.start()
    }

    private func finished(_ e: Exit) {
        lock.lock()
        exit = e
        lock.unlock()
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return exit == nil
    }

    /// Signals the whole process group.
    func signal(_ sig: Int32) {
        guard isRunning else { return }
        _ = killpg(pid, sig)
    }

    /// SIGTERM now, SIGKILL a second later if anything in the group is left.
    func terminate() {
        signal(SIGTERM)
        let pid = self.pid
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            // The group may outlive its leader (a grandchild); kill it either way.
            _ = killpg(pid, SIGKILL)
        }
    }
}
#endif
