import Foundation
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// `glancectl statusline`: a Claude Code status-line command that passes the
/// plan limits Claude Code hands it on to Glance.
///
/// Claude Code runs the configured command with JSON on stdin and shows what
/// it prints (https://code.claude.com/docs/en/statusline). That JSON carries
/// `rate_limits.five_hour` and `rate_limits.seven_day` for subscribers, so
/// the limits page needs no token and calls no usage endpoint. With `chain`
/// the user's own status line still runs and its output is printed
/// unchanged; without it one short line is printed.
///
/// It never fails on Glance's account: with the engine down or not set up
/// the line is still printed.
public final class StatusLine {
    public struct Result: Equatable {
        /// Exactly what to write to stdout.
        public var stdout: Data
        /// The exit status: the chained command's, else 0.
        public var status: Int32
        /// What happened to the report, for `GLANCE_HOOK_LOG` and tests.
        public var outcome: String
    }

    public var environment: [String: String]
    /// Makes the client; throws when Glance is not set up (no token).
    public var connect: () throws -> ControlClient
    /// The user's own status-line command, run through `sh -c`.
    public var chain: String?
    /// Where the per-session stamps live.
    public var stateDirectory: URL
    /// Seconds for the report (connect plus reply). Claude Code waits for
    /// the command before it shows the line, so this stays short.
    public var reportTimeout: Double = 1
    /// A session reports at most this often while its limit numbers stand still.
    public var minimumInterval: Double = 5
    public var now: () -> Date = { Date() }
    /// Sends the report; replaced in tests.
    public var send: (ControlClient, JSONValue, Double) throws -> JSONValue = { client, report, timeout in
        try client.call("POST", "/v1/agents/report", report, timeout: timeout)
    }

    private let lock = NSLock()
    private var child: Process?

    public init(chain: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment, connect: @escaping () throws -> ControlClient) {
        self.chain = chain
        self.environment = environment
        self.connect = connect
        stateDirectory = StatusLine.defaultStateDirectory(environment)
    }

    /// `$XDG_STATE_HOME/glance/statusline` (`~/.local/state/glance/statusline`).
    public static func defaultStateDirectory(_ environment: [String: String]) -> URL {
        #if os(Windows)
        return WindowsFolders.state(environment).appendingPathComponent("statusline")
        #else
        let base = environment["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory()).appendingPathComponent(".local/state")
        return base.appendingPathComponent("glance/statusline")
        #endif
    }

    // MARK: Reading Claude Code's JSON

    /// The limit windows in a status-line payload, in the report's form.
    /// Empty when `rate_limits` is absent (API-key users, or before the
    /// session's first answer); a window may be missing on its own.
    public static func limits(_ payload: JSONValue) -> [JSONValue] {
        var out: [JSONValue] = []
        for (key, minutes) in [("five_hour", 300.0), ("seven_day", 10_080.0)] {
            guard let window = payload["rate_limits"]?[key], let used = window["used_percentage"]?.double, used.isFinite else { continue }
            out.append(Report.object([
                ("name", .string(key)), ("usedPercent", .number(used)),
                ("resetsAt", Report.number(window["resets_at"]?.double)), ("windowMinutes", .number(minutes)),
            ]))
        }
        return out
    }

    /// The agent report for a payload: event `update` with the limits (an
    /// empty list when there are none, which still marks the report as one
    /// that never makes a session row), context use and the session's
    /// dollar total. Nil without a session id.
    public static func report(_ payload: JSONValue, at: Date) -> JSONValue? {
        guard let session = payload["session_id"]?.string, !session.isEmpty else { return nil }
        return Report.object([
            ("agent", "claude"), ("session", .string(session)), ("event", "update"),
            ("at", .number((at.timeIntervalSince1970 * 1000).rounded() / 1000)),
            ("machine", .string(HookSupport.machine)),
            ("limits", .array(limits(payload))),
            ("contextPercent", Report.number(payload["context_window"]?["used_percentage"]?.double)),
            ("cost", Report.number(payload["cost"]?["total_cost_usd"]?.double)),
        ])
    }

    /// The line printed when no other status line is chained: model,
    /// context use and the limits, e.g. `Opus · ctx 8% · 5h 24% · week 41%`.
    public static func ownLine(_ payload: JSONValue) -> String {
        var parts: [String] = []
        if let model = payload["model"]?["display_name"]?.string, !model.isEmpty { parts.append(model) }
        func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }
        if let context = payload["context_window"]?["used_percentage"]?.double { parts.append("ctx " + percent(context)) }
        if let five = payload["rate_limits"]?["five_hour"]?["used_percentage"]?.double { parts.append("5h " + percent(five)) }
        if let week = payload["rate_limits"]?["seven_day"]?["used_percentage"]?.double { parts.append("week " + percent(week)) }
        return parts.isEmpty ? "Glance" : parts.joined(separator: " · ")
    }

    // MARK: Running

    /// Runs one status-line call: the report (in the background, so the
    /// user's own command is not held up) and the line.
    public func run(input: Data) -> Result {
        let payload = (try? JSONValue.parse(input)).flatMap { $0.object != nil ? $0 : nil }
        let group = DispatchGroup()
        let outcome = Outcome()
        if let payload {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                outcome.set(self.reportLimits(payload))
                group.leave()
            }
        } else {
            outcome.set("ignored: input is not a JSON object")
        }

        var stdout = Data()
        var status: Int32 = 0
        if let chain, !chain.trimmingCharacters(in: .whitespaces).isEmpty {
            (stdout, status) = runChain(chain, input: input)
        } else if let payload {
            stdout = Data((StatusLine.ownLine(payload) + "\n").utf8)
        }
        if group.wait(timeout: .now() + reportTimeout + 0.5) == .timedOut { outcome.set("engine unreachable: timed out") }
        return Result(stdout: stdout, status: status, outcome: outcome.value)
    }

    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var text = "?"
        func set(_ value: String) { lock.locked { if text == "?" { text = value } } }
        var value: String { lock.locked { text } }
    }

    /// Sends the report unless the same numbers went out moments ago.
    func reportLimits(_ payload: JSONValue) -> String {
        if environment["GLANCE_HOOK_DISABLE"] == "1" { return "disabled" }
        let at = now()
        guard let report = StatusLine.report(payload, at: at), let session = payload["session_id"]?.string else { return "ignored: no session id" }
        let signature = StatusLine.signature(payload)
        let stamp = stampURL(session)
        if let old = try? String(contentsOf: stamp, encoding: .utf8), old == signature,
           let modified = (try? FileManager.default.attributesOfItem(atPath: stamp.path))?[.modificationDate] as? Date,
           abs(at.timeIntervalSince(modified)) < minimumInterval {
            return "throttled"
        }
        guard let client = try? connect() else { return "skipped: Glance is not set up" }
        let outcome: String
        do {
            let reply = try send(client, report, reportTimeout)
            outcome = "reported: \(reply["status"]?.string ?? "ok")"
        } catch {
            outcome = "engine unreachable: \(error)"
        }
        writeStamp(stamp, signature, at: at)
        return outcome
    }

    /// The limit numbers as text: a change in them is reported at once.
    static func signature(_ payload: JSONValue) -> String {
        limits(payload).map { w in
            "\(w["name"]?.string ?? "?"):\(String(format: "%.1f", w["usedPercent"]?.double ?? 0))@\(Int(w["resetsAt"]?.double ?? 0))"
        }.joined(separator: "|")
    }

    func stampURL(_ session: String) -> URL {
        let safe = session.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") } && session.count <= 80
        return stateDirectory.appendingPathComponent((safe ? session : SHA256.hex(session)) + ".stamp")
    }

    private func writeStamp(_ url: URL, _ signature: String, at: Date) {
        let fm = FileManager.default
        let fresh = !fm.fileExists(atPath: url.path)
        try? fm.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try? Data(signature.utf8).write(to: url, options: .atomic)
        try? fm.setAttributes([.modificationDate: at], ofItemAtPath: url.path)
        guard fresh else { return }
        // A session's first report: clear out stamps of sessions long gone.
        for name in (try? fm.contentsOfDirectory(atPath: stateDirectory.path)) ?? [] where name.hasSuffix(".stamp") {
            let path = stateDirectory.appendingPathComponent(name).path
            if let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date, at.timeIntervalSince(modified) > 3 * 86_400 {
                try? fm.removeItem(atPath: path)
            }
        }
    }

    // MARK: The user's own status line

    /// Runs `command` through `sh -c` (on Windows, the shell Claude Code
    /// uses) with the same stdin and environment and returns its output and
    /// exit status untouched.
    func runChain(_ command: String, input: Data) -> (Data, Int32) {
        // A command that exits without reading its input closes the pipe
        // under our write: that must be an error, not a signal that ends us.
        let process = Process()
        #if os(Windows)
        // The shell Claude Code itself would have run it in.
        let (shell, arguments) = StatusLine.windowsShell(environment)
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = arguments + [command]
        #else
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        #endif
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        do { try process.run() } catch { return (Data(), 127) }
        lock.locked { child = process }
        defer { lock.locked { child = nil } }
        // Feed stdin from another thread: a command that does not read it
        // must not block us.
        DispatchQueue.global().async {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let output = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return (output, process.terminationReason == .exit ? process.terminationStatus : 1)
    }

    #if os(Windows)
    /// The shell Claude Code runs a status line in on Windows: Git Bash when
    /// there is one (`CLAUDE_CODE_GIT_BASH_PATH`, else the bash next to the
    /// `git` on `PATH`, else Git's usual folder), else PowerShell.
    static func windowsShell(_ environment: [String: String]) -> (String, [String]) {
        let fm = FileManager.default
        func value(_ key: String) -> String? {
            environment.first { $0.key.uppercased() == key }.map(\.value).flatMap { $0.isEmpty ? nil : $0 }
        }
        var candidates: [String] = []
        if let bash = value("CLAUDE_CODE_GIT_BASH_PATH") { candidates.append(bash) }
        // Git puts `git.exe` in `cmd` (and `bin`); its bash is in `bin`.
        for dir in (value("PATH") ?? "").split(separator: ";").map(String.init) where fm.fileExists(atPath: dir + "\\git.exe") {
            candidates.append(URL(fileURLWithPath: dir, isDirectory: true).deletingLastPathComponent().appendingPathComponent("bin/bash.exe").path)
        }
        for root in [value("PROGRAMFILES"), value("PROGRAMW6432"), "C:\\Program Files"].compactMap({ $0 }) {
            candidates.append(root + "\\Git\\bin\\bash.exe")
        }
        if let bash = candidates.first(where: { fm.fileExists(atPath: $0) }) { return (bash, ["-c"]) }
        let system = value("SYSTEMROOT") ?? "C:\\Windows"
        return (system + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", ["-NoProfile", "-NonInteractive", "-Command"])
    }
    #endif

    /// Stops the chained command: Claude Code cancels a status line that is
    /// still running when the next update comes.
    public func cancel() {
        lock.locked { child }?.terminate()
    }

    // MARK: Command line

    /// `glancectl statusline [--chain COMMAND]`: reads stdin, prints the line.
    public static func main(chain: String?, connect: @escaping () throws -> ControlClient) -> Int32 {
        let started = Date()
        let env = ProcessInfo.processInfo.environment
        let line = StatusLine(chain: chain, environment: env, connect: connect)
        #if os(Windows)
        Win32.onConsoleStop { _ in
            line.cancel()
            exit(0)
        }
        let sources: [Any] = []
        #else
        var sources: [DispatchSourceSignal] = []
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler {
                line.cancel()
                exit(0)
            }
            source.resume()
            sources.append(source)
        }
        #endif
        let result = line.run(input: AgentCLI.readStdin(limit: 8 << 20))
        FileHandle.standardOutput.write(result.stdout)
        if let path = env["GLANCE_HOOK_LOG"], !path.isEmpty {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let text = "\(ISO8601DateFormatter().string(from: started)) claude statusline \(ms)ms \(result.outcome)\n"
            #if os(Windows)
            Win32.append(Array(text.utf8), to: path)
            #else
            let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            if fd >= 0 {
                let bytes = Array(text.utf8)
                _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                close(fd)
            }
            #endif
        }
        _ = sources
        return result.status
    }
}
