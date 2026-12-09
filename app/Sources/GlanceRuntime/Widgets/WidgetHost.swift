import Foundation
import GlanceControl
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Limits that keep a misbehaving script from hurting the engine.
public struct WidgetLimits: Sendable {
    /// Longest stdout line (one frame), in bytes.
    public var maxLineBytes = 4 * 1024 * 1024
    /// Frames per second, averaged over `rateWindow`.
    public var maxFramesPerSecond = 60.0
    /// Stdout bytes per second, averaged over `rateWindow`.
    public var maxBytesPerSecond = 8.0 * 1024 * 1024
    public var rateWindow = 2.0
    /// Retry delays after failures: first, then doubling up to the maximum.
    public var firstRetry = 2.0
    public var maxRetry = 300.0
    /// Stderr lines kept for the error page.
    public var stderrLines = 12
    /// A streaming script that ran this long counts as healthy again.
    public var healthyAfter = 60.0
    public init() {}
}

/// Runs one widget script and keeps its latest frame. Thread-safe; the
/// process is managed on a private serial queue and the frame is read under
/// a lock by the screens that show it.
///
/// Protocol: the script prints one JSON draw-command list per line on
/// stdout; each line replaces the page. Touches arrive as JSON lines on stdin.
/// A script that exits runs again after its interval; one that keeps running
/// can animate by printing more lines. See docs/widgets.md.
public final class WidgetHost: @unchecked Sendable {
    public let name: String
    public let url: URL
    public var pageID: String { WidgetHost.pageID(name) }
    public static func pageID(_ name: String) -> String { "widget:" + name }

    /// Where widgets may keep small state between runs (`$GLANCE_STATE_DIR`).
    public static var stateDirectory: URL {
        #if os(Windows)
        return WindowsFolders.cache().appendingPathComponent("widgets")
        #else
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache")
        return caches.appendingPathComponent("glance/widgets")
        #endif
    }

    /// Called (on the widget queue) after a new frame or a state change.
    public var onUpdate: (() -> Void)?
    /// Log lines for the engine's log.
    public var log: ((String) -> Void)?
    /// Rewrites the command line before launch, e.g. to run the script in a
    /// sandbox (the page maker's checker does). Set before `start()`.
    public var commandWrapper: ((URL, [String]) -> (URL, [String]))?
    /// `$GLANCE_STATE_DIR` for this widget instead of the shared folder. Set before `start()`.
    public var stateDirectoryOverride: URL?

    private let queue: DispatchQueue
    private let finder: InterpreterFinder
    private let limits: WidgetLimits
    private let environment: () -> [String: String]
    private let runtime: () -> String?

    // Queue-confined.
    private var spec = WidgetSpec()
    private var process: ChildProcess?
    private var runID = 0
    private var runStart = Date()
    private var gotFrameThisRun = false
    private var killReason: WidgetError?
    private var lineError: WidgetError?
    private var stdinFD: Int32 = -1
    private var exitStatus: ChildProcess.Exit?
    private var stdoutClosed = false
    private var failures = 0
    private var timer: DispatchSourceTimer?
    private var watchdog: DispatchSourceTimer?
    private var stopped = true
    private var pendingTouch: JSONValue?

    // Shared with readers and screens, under `lock`.
    private let lock = NSLock()
    private var _program: DrawProgram?
    private var _version = 0
    private var _state: WidgetSnapshot.State = .starting
    private var _stderr: [String] = []
    private var _frames = 0
    private var _runs = 0
    private var _title: String
    private var _lastError: WidgetError?
    private var pendingLine: [UInt8]?
    private var parseScheduled = false
    private var rateWindowStart = Date()
    private var rateLines = 0
    private var rateBytes = 0
    private var lineNumber = 0

    public init(url: URL, name: String? = nil, queue: DispatchQueue, finder: InterpreterFinder = InterpreterFinder(),
                limits: WidgetLimits = WidgetLimits(), environment: @escaping () -> [String: String] = { [:] },
                runtime: @escaping () -> String? = { nil }) {
        self.url = url
        self.name = name ?? WidgetFiles.name(of: url)
        self.queue = queue
        self.finder = finder
        self.limits = limits
        self.environment = environment
        self.runtime = runtime
        self._title = self.name
    }

    // MARK: Reading (any thread)

    /// The latest valid drawing and a number that changes with every frame.
    public var program: (DrawProgram?, Int) { locked { (_program, _version) } }
    public var state: WidgetSnapshot.State { locked { _state } }
    public var title: String { locked { _title } }
    public var stderrTail: [String] { locked { _stderr } }
    /// The most recent failure (a crash, a timeout, a reported error), kept after recovery.
    public var lastError: WidgetError? { locked { _lastError } }

    public var snapshot: WidgetSnapshot {
        locked {
            WidgetSnapshot(id: pageID, name: name, title: _title, path: url.path, state: _state,
                           frames: _frames, runs: _runs, lastStderr: _stderr)
        }
    }

    // MARK: Control

    /// Reads the header and runs the script.
    public func start() {
        queue.async { [self] in
            stopped = false
            failures = 0
            reloadSpec()
            launch(touch: nil)
        }
    }

    /// Restarts after the file changed: kills a running script, forgets the
    /// failure count and runs it again now.
    public func reload() {
        queue.async { [self] in
            guard !stopped else { return }
            failures = 0
            kill(reason: nil)
            reloadSpec()
            locked { _state = .starting }
            launch(touch: nil)
        }
    }

    /// Stops the script for good.
    public func stop() {
        queue.sync {
            stopped = true
            timer?.cancel()
            timer = nil
            kill(reason: nil)
        }
    }

    /// Passes a touch to the script. A script that is not running is started
    /// with the touch (in `GLANCE_TOUCH` and on stdin), so a tap can refresh
    /// a periodic widget. A tap on the error page retries at once.
    public func send(touch: JSONValue) {
        queue.async { [self] in
            guard !stopped else { return }
            if process != nil {
                writeStdin(touch)
            } else {
                timer?.cancel()
                timer = nil
                launch(touch: touch)
            }
        }
    }

    // MARK: Running

    private func reloadSpec() {
        let source = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        spec = WidgetSpec.parse(source)
        let title = spec.title ?? name
        locked { _title = title }
    }

    private func launch(touch: JSONValue?) {
        guard !stopped, process == nil else { return }
        timer?.cancel()
        timer = nil
        #if os(Windows)
        // Never unsandboxed: the page says why, and a tap asks again.
        let refusal = WidgetError.reported(WidgetSandbox.windowsRefusal)
        log?("widget \(name): not started, no sandbox on Windows")
        locked {
            _lastError = refusal
            _state = .failed(message: refusal.description, retry: .distantPast)
        }
        notify()
        return
        #endif
        let executable = FileManager.default.isExecutableFile(atPath: url.path)
        let command: (URL, [String])
        switch finder.command(for: url, runtime: spec.runtime ?? runtime(), isExecutable: executable) {
        case .success(let c): command = commandWrapper?(c.0, c.1) ?? c
        case .failure(let error):
            fail(error)
            return
        }

        runID += 1
        let id = runID
        runStart = Date()
        gotFrameThisRun = false
        killReason = nil
        lineError = nil
        exitStatus = nil
        stdoutClosed = false
        locked {
            _runs += 1
            rateWindowStart = Date()
            rateLines = 0
            rateBytes = 0
            lineNumber = 0
            pendingLine = nil
            parseScheduled = false
            _stderr.removeAll() // the error page shows the latest run's lines
            if case .failed = _state {} else { _state = .running }
        }

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = finder.pathVariable
        for (k, v) in environment() { env[k] = v }
        env["GLANCE_WIDGET"] = name
        env["GLANCE_RUN"] = String(locked { _runs })
        env["GLANCE_INTERVAL"] = String(Int(spec.effectiveInterval))
        if let touch { env["GLANCE_TOUCH"] = touch.serialized() }
        env["GLANCE_STATE_DIR"] = (stateDirectoryOverride ?? WidgetHost.stateDirectory).path
        // Python buffers stdout when it is not a terminal; frames are lines.
        env["PYTHONUNBUFFERED"] = "1"
        env["NO_COLOR"] = "1"
        let p: ChildProcess
        do {
            p = try ChildProcess(executable: command.0.path, arguments: command.1, environment: env,
                                 directory: url.deletingLastPathComponent().path) { [weak self] status in
                guard let self else { return }
                self.queue.async { self.exited(id, status) }
            }
        } catch {
            fail(.launch("\(error)"))
            return
        }
        process = p
        stdinFD = p.stdin
        #if !os(Windows)
        _ = fcntl(stdinFD, F_SETFL, fcntl(stdinFD, F_GETFL) | O_NONBLOCK)
        #endif
        if let touch { writeStdin(touch) }
        let outFD = p.stdout, errFD = p.stderr
        startReader(fd: outFD, run: id, isStdout: true)
        startReader(fd: errFD, run: id, isStdout: false)

        let w = DispatchSource.makeTimerSource(queue: queue)
        w.schedule(deadline: .now() + 0.5, repeating: 0.5)
        w.setEventHandler { [weak self] in self?.checkTimeouts(id) }
        w.resume()
        watchdog?.cancel()
        watchdog = w
        notify()
    }

    private func checkTimeouts(_ id: Int) {
        guard id == runID, process != nil else { return }
        let elapsed = Date().timeIntervalSince(runStart)
        if !gotFrameThisRun, elapsed > spec.timeout {
            kill(reason: .timeout("No frame within \(Int(spec.timeout)) s."))
        } else if spec.interval != nil, elapsed > spec.timeout {
            kill(reason: .timeout("Still running after \(Int(spec.timeout)) s. A script with interval= must exit; drop interval= to keep it running."))
        } else if elapsed > limits.healthyAfter, gotFrameThisRun {
            failures = 0
        }
    }

    private func writeStdin(_ touch: JSONValue) {
        guard stdinFD >= 0 else { return }
        let bytes = Array((touch.serialized() + "\n").utf8)
        // Non-blocking: a script that never reads stdin just misses touches.
        _ = bytes.withUnsafeBytes { write(stdinFD, $0.baseAddress, $0.count) }
    }

    /// Terminates the running script. With a reason the run ends as a
    /// failure; without one it is a deliberate stop and nothing is reported.
    private func kill(reason: WidgetError?) {
        guard let p = process else { return }
        p.terminate()
        if let reason {
            killReason = reason
        } else {
            runID += 1 // ignore whatever the old run still says
            cleanup()
        }
    }

    private func cleanup() {
        watchdog?.cancel()
        watchdog = nil
        if stdinFD >= 0 { close(stdinFD) }
        stdinFD = -1
        // Whatever the script left running in its group goes with it.
        process?.terminate()
        process = nil
    }

    private func exited(_ id: Int, _ status: ChildProcess.Exit) {
        guard id == runID else { return }
        exitStatus = status
        if stdoutClosed {
            finishRun()
        } else {
            // Let the reader deliver the last line; a grandchild holding the
            // pipe open must not stall us for long.
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, id == self.runID, self.process != nil else { return }
                self.finishRun()
            }
        }
    }

    private func stdoutEnded(_ id: Int) {
        guard id == runID else { return }
        stdoutClosed = true
        if exitStatus != nil, process != nil { finishRun() }
    }

    private func finishRun() {
        guard let status = exitStatus, process != nil else { return }
        parsePending(runID) // a last line may still be waiting
        cleanup()
        if let reason = killReason { fail(reason); return }
        switch status {
        case .signalled(let sig): fail(.signalled(sig)); return
        case .exited(let code) where code != 0: fail(.exited(code)); return
        default: break
        }
        if !gotFrameThisRun { fail(lineError ?? .noOutput); return }
        failures = 0
        let interval = spec.effectiveInterval
        let next = Date().addingTimeInterval(interval)
        if case .failed(let message, _) = state {
            // A reported error or a bad line stays up until the next good frame.
            schedule(after: interval, state: .failed(message: message, retry: next))
        } else {
            schedule(after: interval, state: .waiting(next: next))
        }
    }

    private func fail(_ error: WidgetError) {
        failures += 1
        let delay = min(limits.maxRetry, limits.firstRetry * pow(2, Double(max(0, failures - 1))))
        log?("widget \(name): \(error)")
        locked { _lastError = error }
        schedule(after: delay, state: .failed(message: error.description, retry: Date().addingTimeInterval(delay)))
    }

    private func schedule(after delay: Double, state: WidgetSnapshot.State) {
        locked { _state = state }
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + delay)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.timer = nil
            self.launch(touch: nil)
        }
        t.resume()
        timer = t
        notify()
    }

    private func notify() { onUpdate?() }

    // MARK: Output

    private func startReader(fd: Int32, run id: Int, isStdout: Bool) {
        let t = Thread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 65536)
            var line: [UInt8] = []
            var overflow = false
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                guard let self else { break }
                if overflow { continue }
                var start = 0
                for i in 0..<n where buffer[i] == 0x0A {
                    line.append(contentsOf: buffer[start..<i])
                    start = i + 1
                    if isStdout { self.stdoutLine(line, run: id) } else { self.stderrLine(line) }
                    line.removeAll(keepingCapacity: true)
                }
                line.append(contentsOf: buffer[start..<n])
                if isStdout, line.count > self.limits.maxLineBytes {
                    overflow = true
                    line = []
                    self.queue.async { if id == self.runID { self.kill(reason: .runaway("A line of output is longer than \(self.limits.maxLineBytes / 1024 / 1024) MB.")) } }
                }
            }
            if let self {
                if !line.isEmpty, !overflow { if isStdout { self.stdoutLine(line, run: id) } else { self.stderrLine(line) } }
                if isStdout { self.queue.async { self.stdoutEnded(id) } }
            }
            close(fd)
        }
        t.name = "glance.widget.\(name).\(isStdout ? "out" : "err")"
        t.start()
    }

    private func stderrLine(_ bytes: [UInt8]) {
        var text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if text.count > 300 { text = String(text.prefix(300)) + "…" }
        locked {
            _stderr.append(text)
            if _stderr.count > limits.stderrLines { _stderr.removeFirst(_stderr.count - limits.stderrLines) }
        }
    }

    private func stdoutLine(_ bytes: [UInt8], run id: Int) {
        let trimmed = bytes.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
        guard !trimmed.isEmpty, !trimmed.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) else { return }
        var runaway: String?
        var schedule = false
        locked {
            lineNumber += 1
            rateLines += 1
            rateBytes += bytes.count
            if Date().timeIntervalSince(rateWindowStart) >= limits.rateWindow {
                rateWindowStart = Date()
                rateLines = 1
                rateBytes = bytes.count
            } else if Double(rateLines) > limits.maxFramesPerSecond * limits.rateWindow {
                runaway = "Printing more than \(Int(limits.maxFramesPerSecond)) frames per second."
                return
            } else if Double(rateBytes) > limits.maxBytesPerSecond * limits.rateWindow {
                runaway = "Printing more than \(Int(limits.maxBytesPerSecond / 1024 / 1024)) MB per second."
                return
            }
            pendingLine = Array(trimmed)
            schedule = !parseScheduled
            parseScheduled = true
        }
        if let runaway {
            queue.async { [self] in if id == runID, killReason == nil { kill(reason: .runaway(runaway)) } }
            return
        }
        if schedule { queue.async { [self] in parsePending(id) } }
    }

    /// Parses the newest line; lines that arrived faster than they could be
    /// parsed are skipped (only the latest frame matters).
    private func parsePending(_ id: Int) {
        let (line, number): ([UInt8]?, Int) = locked {
            parseScheduled = false
            defer { pendingLine = nil }
            return (pendingLine, lineNumber)
        }
        guard let line, id == runID, process != nil || exitStatus != nil else { return }
        let json: JSONValue
        do {
            json = try JSONValue.parse(Data(line))
        } catch {
            let preview = String(decoding: line.prefix(60), as: UTF8.self)
            setError(.badOutput("Line \(number) is not JSON: \(error). It starts: \(preview)"))
            return
        }
        if let message = json["error"]?.string {
            setError(.reported(message))
            gotFrameThisRun = true
            return
        }
        let program = DrawProgram.parse(json)
        if program.commands.isEmpty {
            let first = program.issues.first.map { $0.description } ?? "no commands"
            setError(.badOutput("Line \(number) has nothing to draw: \(first)"))
            return
        }
        gotFrameThisRun = true
        for issue in program.issues.prefix(3) { stderrLine(Array("glance: \(issue)".utf8)) }
        locked {
            _program = program
            _version += 1
            _frames += 1
            if case .failed = _state { _state = .running }
            if case .starting = _state { _state = .running }
        }
        notify()
    }

    /// Shows an error page without killing the script; its next good frame
    /// replaces it.
    private func setError(_ error: WidgetError) {
        if case .badOutput = error { lineError = error }
        log?("widget \(name): \(error)")
        locked { _lastError = error }
        let retry = Date().addingTimeInterval(process == nil ? limits.firstRetry : 0)
        locked { _state = .failed(message: error.description, retry: retry) }
        notify()
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
