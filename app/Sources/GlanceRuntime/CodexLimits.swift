import Foundation
import GlanceCockpit
import GlanceControl
#if os(Windows)
import GlanceCore
#endif

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Codex's plan limits, asked of Codex itself.
///
/// `codex app-server` speaks JSON-RPC over stdio, one JSON object per line:
/// `initialize`, the `initialized` notification, then
/// `account/rateLimits/read`
/// (https://github.com/openai/codex/blob/main/codex-rs/app-server/README.md;
/// shapes checked against the schema `codex app-server generate-json-schema`
/// writes, Codex 0.174). Codex reads its own sign-in; Glance never sees it.
public enum CodexLimits {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// Codex answered that there is nothing to read (not signed in with
        /// a plan, or a provider without usage data).
        case unavailable(String)
        case timedOut
        case failed(String)

        public var description: String {
            switch self {
            case .unavailable(let why): return "no limits: \(why)"
            case .timedOut: return "codex app-server did not answer in time"
            case .failed(let why): return why
            }
        }
    }

    public struct Reading: Equatable, Sendable {
        public var windows: [LimitWindow]
        public var plan: String?
    }

    /// The lines to send, in order. `version` is Glance's.
    static func requests(version: String) -> [String] {
        [
            #"{"id":0,"method":"initialize","params":{"clientInfo":{"name":"glance","title":"Glance","version":"\#(version)"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":1,"method":"account/rateLimits/read"}"#,
        ]
    }

    /// The windows in an `account/rateLimits/read` result: `primary` and
    /// `secondary` of `rateLimits`, each with `usedPercent` and, when Codex
    /// knows them, `windowDurationMins` and `resetsAt`.
    public static func reading(from result: GlanceControl.JSONValue) -> Reading {
        var windows: [LimitWindow] = []
        for name in ["primary", "secondary"] {
            guard let w = result["rateLimits"]?[name], let used = w["usedPercent"]?.double else { continue }
            windows.append(LimitWindow(name: name, usedPercent: used, resetsAt: w["resetsAt"]?.double, windowMinutes: w["windowDurationMins"]?.double))
        }
        return Reading(windows: windows, plan: result["rateLimits"]?["planType"]?.string)
    }

    /// What one line from the server means for the call with id 1.
    /// Nil: something else (the `initialize` reply, a notification).
    static func answer(_ line: String) -> Result<Reading, Failure>? {
        guard let json = try? GlanceControl.JSONValue.parse(Data(line.utf8)), json["id"]?.int == 1 else { return nil }
        if let error = json["error"] {
            let message = error["message"]?.string ?? "error \(error["code"]?.int ?? 0)"
            // -32600 is how Codex says "nothing to read here" (no account
            // sign-in, or `usageUnavailable` for a provider without usage).
            return .failure(error["code"]?.int == -32600 ? .unavailable(message) : .failed(message))
        }
        guard let result = json["result"] else { return .failure(.failed("reply without a result")) }
        return .success(reading(from: result))
    }

    /// Starts `codex app-server`, asks once and ends it. Blocks the calling
    /// thread for at most `timeout` seconds.
    public static func read(executable: URL, environment: [String: String], version: String = "0", timeout: Double = 20) -> Result<Reading, Failure> {
        let process: ChildProcess
        do {
            process = try ChildProcess(executable: executable.path, arguments: ["app-server"], environment: environment,
                                       directory: FileManager.default.temporaryDirectory.path, onExit: { _ in })
        } catch {
            return .failure(.failed("\(error)"))
        }
        defer {
            close(process.stdin)
            process.terminate()
            close(process.stdout)
            close(process.stderr)
        }
        #if os(Windows)
        let text = requests(version: version).joined(separator: "\n") + "\n"
        let sent = Array(text.utf8).withUnsafeBytes { write(process.stdin, $0.baseAddress, $0.count) }
        guard sent == text.utf8.count else { return .failure(.failed("could not write to codex app-server")) }
        // Windows pipes cannot be polled: look every 20 ms. What it logs is
        // not ours to keep; drain it so it never blocks.
        let out = pipeHandle(process.stdout), err = pipeHandle(process.stderr)
        let deadline = Date().addingTimeInterval(timeout)
        var pending = [UInt8]()
        while true {
            guard deadline.timeIntervalSinceNow > 0 else { return .failure(.timedOut) }
            if let err { _ = WindowsProcess.readAvailable(err) }
            guard let out, let bytes = WindowsProcess.readAvailable(out) else {
                return .failure(.failed("codex app-server ended without an answer"))
            }
            if bytes.isEmpty {
                usleep(20_000)
                continue
            }
            pending += bytes
            guard pending.count < 4 << 20 else { return .failure(.failed("codex app-server sent too much")) }
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                if let answer = answer(line) { return answer }
            }
        }
        #else
        // What it logs is not ours to keep; drain it so it never blocks.
        let stderr = process.stderr
        _ = fcntl(stderr, F_SETFL, fcntl(stderr, F_GETFL) | O_NONBLOCK)
        let text = requests(version: version).joined(separator: "\n") + "\n"
        let sent = Array(text.utf8).withUnsafeBytes { write(process.stdin, $0.baseAddress, $0.count) }
        guard sent == text.utf8.count else { return .failure(.failed("could not write to codex app-server")) }

        let deadline = Date().addingTimeInterval(timeout)
        var pending = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return .failure(.timedOut) }
            var fds = [pollfd(fd: process.stdout, events: Int16(POLLIN), revents: 0), pollfd(fd: stderr, events: Int16(POLLIN), revents: 0)]
            let ready = poll(&fds, 2, Int32(min(left, 1) * 1000))
            if ready < 0, errno != EINTR { return .failure(.failed("poll: \(String(cString: strerror(errno)))")) }
            if fds[1].revents != 0 { _ = readBytes(stderr, &buffer, buffer.count) }
            guard ready > 0, fds[0].revents != 0 else { continue }
            let n = readBytes(process.stdout, &buffer, buffer.count)
            if n == 0 { return .failure(.failed("codex app-server ended without an answer")) }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .failure(.failed("read: \(String(cString: strerror(errno)))"))
            }
            pending += buffer[0..<n]
            guard pending.count < 4 << 20 else { return .failure(.failed("codex app-server sent too much")) }
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                if let answer = answer(line) { return answer }
            }
        }
        #endif
    }
}

#if !os(Windows)
/// The system's `read`, which `CodexLimits.read` hides inside the enum.
@inline(__always)
private func readBytes(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
    read(fd, buffer, count)
}
#endif

/// Keeps Codex's limits in the cockpit: one reading when the engine starts
/// and one every five minutes while the cockpit knows a Codex session.
final class CodexLimitsPoller: @unchecked Sendable {
    typealias Reader = @Sendable () -> Result<CodexLimits.Reading, CodexLimits.Failure>?

    let store: CockpitStore
    /// Reads once; nil when Codex is not installed (nothing to do).
    var reader: Reader
    var interval: TimeInterval = 300
    var log: (@Sendable (String) -> Void)?
    var clock: @Sendable () -> Date = { Date() }

    private let queue = DispatchQueue(label: "glance.codex-limits", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lastRead: Date?
    private var lastNote: String?
    private var readOnce = false

    init(store: CockpitStore, reader: @escaping Reader) {
        self.store = store
        self.reader = reader
    }

    /// The reader for this computer's `codex`, found the way widgets find tools.
    static func system(finder: InterpreterFinder = InterpreterFinder(), version: String) -> Reader {
        {
            guard let codex = finder.find("codex") else { return nil }
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = finder.pathVariable
            return CodexLimits.read(executable: codex, environment: env, version: version)
        }
    }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 2, repeating: 15)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }

    /// Whether a reading is due: the first one always, later ones only
    /// while a Codex session is open.
    func isDue(at now: Date) -> Bool {
        guard readOnce, let lastRead else { return true }
        guard now.timeIntervalSince(lastRead) >= interval else { return false }
        return store.state.sessions.values.contains { $0.kind == .codex && !$0.ended }
    }

    /// One step of the timer (also called by tests).
    func tick() {
        let now = clock()
        guard isDue(at: now) else { return }
        readOnce = true
        lastRead = now
        guard let result = reader() else { return }
        switch result {
        case .success(let reading):
            note("codex limits: \(reading.windows.count) window(s)")
            guard !reading.windows.isEmpty else { return }
            // One source, read in order: the newest reading replaces the last.
            store.update { state in
                state.limits[.codex] = PlanLimits(windows: reading.windows, receivedAt: now, plan: reading.plan)
                state.revision += 1
            }
        case .failure(let failure):
            note("codex limits: \(failure)")
        }
    }

    /// Logs a line when it differs from the last one, so a poll every five
    /// minutes does not fill the log.
    private func note(_ line: String) {
        guard line != lastNote else { return }
        lastNote = line
        log?(line)
    }
}
