#if os(Windows)
import Foundation
import GlanceCore
import WinSDK

/// Windows: a `WindowsProcess` in a job object of its own (the counterpart
/// of a process group, so ending it ends what it started), with its pipes
/// as C runtime descriptors so the readers share their code with POSIX.
/// Ending it from outside reports `.signalled(SIGTERM)`, as a kill would.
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

    private let process: WindowsProcess
    private let lock = NSLock()
    private var exit: Exit?

    init(executable: String, arguments: [String], environment: [String: String], directory: String,
         onExit: @escaping @Sendable (Exit) -> Void) throws {
        do {
            process = try WindowsProcess(executable: executable, arguments: arguments, environment: environment, directory: directory)
        } catch {
            throw SpawnError(description: "\(error)")
        }
        let ends = process.takePipes()
        stdin = descriptor(owning: ends.stdin, writable: true)
        stdout = descriptor(owning: ends.stdout, writable: false)
        stderr = descriptor(owning: ends.stderr, writable: false)
        pid = process.pid
        let waiter = Thread { [process, weak self] in
            let code = process.wait(milliseconds: INFINITE) ?? -1
            let result: Exit = process.wasTerminated ? .signalled(SIGTERM) : .exited(code)
            self?.finished(result)
            onExit(result)
        }
        waiter.name = "glance.child.wait"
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

    /// Any signal ends the job: Windows has no softer stop for a console
    /// program that is not attached to ours.
    func signal(_ sig: Int32) {
        guard isRunning else { return }
        process.terminate()
    }

    func terminate() { signal(SIGTERM) }
}
#endif
