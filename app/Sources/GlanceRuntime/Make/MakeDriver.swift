import Foundation
#if os(Windows)
import GlanceCore
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Runs one agent turn to its end. The real one starts the CLI; tests use a
/// scripted one. `run` blocks the calling thread, reports events as they
/// arrive and returns early (killing the run) once `shouldStop` says so.
public protocol MakeAgentDriver: AnyObject {
    func run(_ request: MakeAgentRequest, kind: MakeAgentKind, events: @escaping (MakeAgentEvent) -> Void,
             shouldStop: @escaping () -> Bool) -> MakeAgentOutcome
}

/// Starts `claude` or `codex` headless in the job folder, with the user's
/// normal home directory (so their login works as usual) and the flags in
/// `MakeAgentCLI`, and reads its JSON event stream.
public final class CLIAgentDriver: MakeAgentDriver {
    public let finder: InterpreterFinder
    /// The CLI to run per kind; nil looks it up on the search path.
    public var executables: [MakeAgentKind: URL] = [:]
    public var log: ((String) -> Void)?
    /// Raw output lines, for capturing fixtures and debugging (`GLANCE_MAKE_TRACE=DIR`).
    public var trace: URL?

    public init(finder: InterpreterFinder = InterpreterFinder()) {
        self.finder = finder
        if let dir = ProcessInfo.processInfo.environment["GLANCE_MAKE_TRACE"], !dir.isEmpty { trace = URL(fileURLWithPath: dir) }
    }

    public func run(_ request: MakeAgentRequest, kind: MakeAgentKind, events: @escaping (MakeAgentEvent) -> Void,
                    shouldStop: @escaping () -> Bool) -> MakeAgentOutcome {
        var outcome = MakeAgentOutcome()
        #if os(Windows)
        // The agent's commands would run with the user's rights, unconfined.
        outcome.isError = true
        outcome.error = WidgetSandbox.windowsRefusal
        return outcome
        #endif
        guard let exe = executables[kind] ?? finder.find(kind.executableName) else {
            outcome.isError = true
            outcome.error = "\(kind.displayName) is not installed (no `\(kind.executableName)` on the PATH)."
            return outcome
        }
        let defaultModel = kind == .claude ? MakeAgentCLI.claudeUserModel() : nil
        let args = MakeAgentCLI.arguments(kind, request, defaultModel: defaultModel)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = finder.pathVariable
        for (k, v) in MakeAgentCLI.environment(kind) { env[k] = v }
        log?("make: \(exe.path) \(args.filter { $0 != request.prompt }.joined(separator: " ")) in \(request.directory.path)")

        final class State: @unchecked Sendable {
            let lock = NSLock()
            var exit: ChildProcess.Exit?
            var result: MakeAgentOutcome?
            var stderr: [String] = []
            var stdoutDone = false
        }
        let state = State()
        let child: ChildProcess
        do {
            child = try ChildProcess(executable: exe.path, arguments: args, environment: env, directory: request.directory.path) { exit in
                state.lock.lock(); state.exit = exit; state.lock.unlock()
            }
        } catch {
            outcome.isError = true
            outcome.error = "Could not start \(kind.displayName): \(error)"
            return outcome
        }
        close(child.stdin) // prompts go as arguments; nothing more is coming
        let traceHandle: FileHandle? = trace.flatMap { trace in
            try? FileManager.default.createDirectory(at: trace, withIntermediateDirectories: true)
            let file = trace.appendingPathComponent("\(kind.rawValue)-\(Int(Date().timeIntervalSince1970)).jsonl")
            _ = FileManager.default.createFile(atPath: file.path, contents: nil)
            return try? FileHandle(forWritingTo: file)
        }
        let out = Thread {
            Self.readLines(child.stdout) { line in
                traceHandle?.write(Data((line + "\n").utf8))
                let (evs, result) = MakeAgentCLI.parse(kind, line: line)
                for e in evs { events(e) }
                if let result { state.lock.lock(); state.result = result; state.lock.unlock() }
            }
            state.lock.lock(); state.stdoutDone = true; state.lock.unlock()
        }
        out.start()
        let err = Thread {
            Self.readLines(child.stderr) { line in
                state.lock.lock()
                state.stderr.append(line)
                if state.stderr.count > 40 { state.stderr.removeFirst() }
                state.lock.unlock()
            }
        }
        err.start()

        var stopped = false
        while true {
            state.lock.lock()
            let exited = state.exit != nil && state.stdoutDone
            state.lock.unlock()
            if exited { break }
            if shouldStop() {
                stopped = true
                child.terminate()
                // Give it a moment to go; the group is killed a second later regardless.
                let until = Date().addingTimeInterval(3)
                while Date() < until {
                    state.lock.lock(); let gone = state.exit != nil; state.lock.unlock()
                    if gone { break }
                    usleep(50_000)
                }
                break
            }
            usleep(100_000)
        }
        let until = Date().addingTimeInterval(1)
        while out.isExecuting || err.isExecuting, Date() < until { usleep(20_000) }
        try? traceHandle?.close()

        state.lock.lock()
        defer { state.lock.unlock() }
        outcome = state.result ?? MakeAgentOutcome()
        if case .exited(let code)? = state.exit { outcome.exitCode = code }
        if stopped {
            outcome.isError = true
            outcome.error = outcome.error ?? "stopped"
            return outcome
        }
        let failedExit = outcome.exitCode.map { $0 != 0 } ?? true
        if state.result == nil || failedExit && outcome.error == nil {
            outcome.isError = true
            outcome.error = MakeAgentCLI.explain(kind, stderr: state.stderr, exitCode: outcome.exitCode)
        }
        if !state.stderr.isEmpty { log?("make: \(kind.rawValue) stderr: " + state.stderr.suffix(3).joined(separator: " | ")) }
        return outcome
    }

    /// Reads a file descriptor line by line until it closes.
    static func readLines(_ fd: Int32, _ line: (String) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        var pending: [UInt8] = []
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            var start = 0
            for i in 0..<n where buffer[i] == 0x0A {
                pending.append(contentsOf: buffer[start..<i])
                start = i + 1
                line(String(decoding: pending, as: UTF8.self))
                pending.removeAll(keepingCapacity: true)
            }
            pending.append(contentsOf: buffer[start..<n])
            // A runaway line (a huge tool result) is dropped rather than kept growing.
            if pending.count > 16 * 1024 * 1024 { pending.removeAll() }
        }
        if !pending.isEmpty { line(String(decoding: pending, as: UTF8.self)) }
        close(fd)
    }
}
