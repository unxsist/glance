import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol

/// What the checker saw when it ran a widget.
public struct WidgetCheckReport: @unchecked Sendable {
    public var file: URL
    public var title: String
    public var problems: [CheckProblem] = []
    /// The page as a board shows it, per theme name (`neon`, `amber`, `matrix`).
    public var renders: [(theme: String, bitmap: Bitmap)] = []
    /// The last good drawing, as JSON draw commands.
    public var program: JSONValue?
    /// Seconds from start to the first frame.
    public var firstFrame: Double?
    /// Declared refresh interval; nil for a script that keeps running.
    public var interval: Double?
    public var keepsRunning = false
    /// Bytes of a full repaint over the serial link (exact encoding).
    public var fullFrameBytes = 0
    /// While animating: frames and link bytes per second.
    public var framesPerSecond: Double?
    public var bytesPerSecond: Double?
    /// What happened when the page was tapped.
    public var touch: String?
    public var stderr: [String] = []
    public var sandbox: String = ""
    public var seconds: Double = 0

    /// No errors. Warnings are fed back to the agent but do not hold a page back.
    public var passed: Bool { !problems.contains { $0.severity == .error } }
    public var errors: [CheckProblem] { problems.filter { $0.severity == .error } }
    public var warnings: [CheckProblem] { problems.filter { $0.severity == .warning } }

    public func render(_ theme: String) -> Bitmap? { renders.first { $0.theme == theme }?.bitmap ?? renders.first?.bitmap }

    /// The report as plain text, for a person or the generating agent.
    public func text(pictures: [String] = []) -> String {
        var lines: [String] = []
        let verdict = passed ? (warnings.isEmpty ? "PASSED" : "PASSED with \(warnings.count) warning\(warnings.count == 1 ? "" : "s")")
            : "FAILED: \(errors.count) error\(errors.count == 1 ? "" : "s")"
        lines.append("CHECK \(file.lastPathComponent) (\(title)): \(verdict)")
        if let firstFrame { lines.append(String(format: "first frame after %.1f s", firstFrame)) } else { lines.append("no frame was drawn") }
        if let interval { lines.append("runs every \(Int(interval)) s and exits in between") }
        if keepsRunning {
            var line = "keeps running"
            if let fps = framesPerSecond { line += String(format: ", %.1f frames/s", fps) }
            if let bps = bytesPerSecond { line += String(format: ", %.1f KB/s over the link (budget 30)", bps / 1000) }
            lines.append(line)
        }
        if fullFrameBytes > 0 { lines.append(String(format: "full repaint %.1f KB of the 45 KB budget", Double(fullFrameBytes) / 1000)) }
        if let touch { lines.append("touch: \(touch)") }
        if !sandbox.isEmpty { lines.append("ran \(sandbox)") }
        for p in problems.sorted(by: { $0.severity > $1.severity }) { lines.append(p.description) }
        if !pictures.isEmpty { lines.append("Pictures of the page (look at them): " + pictures.joined(separator: " ")) }
        if !stderr.isEmpty { lines.append("stderr (last lines):"); lines += stderr.suffix(8).map { "  " + $0 } }
        return lines.joined(separator: "\n")
    }

    public var json: JSONValue {
        .object([
            ("file", .string(file.path)), ("title", .string(title)), ("passed", .bool(passed)),
            ("problems", .array(problems.map { .object([("severity", .string($0.severity.rawValue)), ("code", .string($0.code)), ("message", .string($0.message))]) })),
            ("firstFrame", firstFrame.map { .number(($0 * 10).rounded() / 10) }), ("interval", interval.map { .number($0) }),
            ("keepsRunning", .bool(keepsRunning)), ("fullFrameBytes", JSONValue(fullFrameBytes)),
            ("framesPerSecond", framesPerSecond.map { .number(($0 * 10).rounded() / 10) }),
            ("bytesPerSecond", bytesPerSecond.map { .number($0.rounded()) }), ("touch", touch.map { .string($0) }),
            ("stderr", .array(stderr.map { .string($0) })), ("sandbox", .string(sandbox)), ("seconds", .number((seconds * 10).rounded() / 10)),
            ("themes", .array(renders.map { .string($0.theme) })),
        ])
    }
}

/// Runs a widget the way the engine does (the real `WidgetHost`, the real
/// renderer) and judges the result: does it start, draw something within
/// its time limit, stay inside the link budget, lay out its text cleanly,
/// survive a tap. Used by the page maker before a page is offered, by the
/// generating agent (through `glanced widget-check`) to look at its own
/// work, and by anyone checking a widget by hand.
public enum WidgetCheck {
    public struct Options {
        public var themes: [Theme] = Theme.all
        /// The longest the whole check may take.
        public var timeLimit: Double = 45
        /// Seconds to watch a widget that keeps running, for animation cost.
        public var observe: Double = 3
        public var touch = true
        public var sandbox: WidgetSandbox = .detected
        public var finder = InterpreterFinder()
        public var runtime: String?
        /// Where the widget may write besides its own state folder.
        public var writable: [URL] = []
        /// Folders and files the widget may not even read (Glance's own
        /// config with the control token), on top of `WidgetSandbox.alwaysHidden`.
        public var hidden: [URL] = []
        public var log: ((String) -> Void)?
        public init() {}
    }

    /// Full repaint budget and the line where a page counts as heavy.
    public static let budgetBytes = 45_000
    public static let heavyBytes = 38_000
    public static let animationBudget = 30_000.0

    public static func run(_ file: URL, options: Options = Options()) -> WidgetCheckReport {
        let started = Date()
        let source = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let spec = WidgetSpec.parse(source)
        var report = WidgetCheckReport(file: file, title: spec.title ?? WidgetFiles.name(of: file))
        report.interval = spec.interval
        report.sandbox = options.sandbox.summary
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else {
            report.problems.append(CheckProblem(.error, "missing", "There is no file at \(file.path)."))
            return report
        }
        // A fresh, empty state folder (no data from an earlier run), and the
        // only place besides `writable` the widget may write to.
        let state = fm.temporaryDirectory.appendingPathComponent("glance-check-\(UUID().uuidString)")
        try? fm.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: state) }
        let theme = options.themes.first ?? .neon

        var limits = WidgetLimits()
        limits.firstRetry = 3600 // one run per check: no retries behind our back
        let host = WidgetHost(url: file, name: WidgetFiles.name(of: file), queue: DispatchQueue(label: "glance.check"),
                              finder: options.finder, limits: limits,
                              environment: { WidgetEnvironment.variables(theme: theme) }, runtime: { options.runtime })
        host.stateDirectoryOverride = state
        let sandbox = options.sandbox
        let writable = [state] + options.writable
        let folder = [file.deletingLastPathComponent()]
        let hidden = options.hidden
        host.commandWrapper = { exe, args in sandbox.wrap(exe, args, writable: writable, readable: folder, hidden: hidden) }
        host.log = options.log
        defer { host.stop() }

        let deadline = started.addingTimeInterval(options.timeLimit)
        let firstLimit = min(spec.timeout + 2, options.timeLimit - 5)
        host.start()

        // 1. The first frame, or a failure.
        let firstBy = started.addingTimeInterval(firstLimit)
        while Date() < firstBy {
            if host.program.0 != nil { break }
            if case .failed = host.state { break }
            usleep(40_000)
        }
        if host.program.0 != nil { report.firstFrame = Date().timeIntervalSince(started) }
        if case .failed(let message, _) = host.state {
            if case .reported(let text)? = host.lastError {
                report.problems.append(CheckProblem(.warning, "error-page", "The widget shows Glance's error page: \"\(text)\". Right when its data source is really unavailable; otherwise fix the cause."))
                if report.firstFrame == nil { report.firstFrame = Date().timeIntervalSince(started) }
            } else {
                // The last thing it said on stderr is usually the reason.
                let said = host.stderrTail.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }).map { " " + String($0.prefix(160)) } ?? ""
                let text = (host.program.0 == nil ? "" : "After drawing, it failed: ") + message + said
                report.problems.append(CheckProblem(.error, failureCode(host.lastError), text))
            }
        } else if host.program.0 == nil {
            report.problems.append(CheckProblem(.error, "timeout", "No frame within \(Int(firstLimit)) s. A widget must print its first frame quickly; fetch in the background or lower timeouts."))
        }

        // 2. Exit-and-rerun or keep running; for the latter, what animating costs.
        if report.firstFrame != nil, case .failed = host.state {} else if report.firstFrame != nil {
            // A script that exits does so right after its frame; give it a moment.
            let settle = Date().addingTimeInterval(1.5)
            while Date() < settle {
                if case .waiting = host.state { break }
                if spec.interval == nil, Date().timeIntervalSince(settle) > -1.0 { break }
                usleep(40_000)
            }
            switch host.state {
            case .running where spec.interval == nil:
                report.keepsRunning = true
                measureAnimation(host, theme: theme, seconds: min(options.observe, max(0, deadline.timeIntervalSinceNow - 8)), into: &report)
            case .waiting:
                if spec.interval == nil {
                    report.problems.append(CheckProblem(.note, "interval", "The script exits but declares no interval=, so it runs again every 60 s."))
                }
            default:
                break
            }
            if let interval = spec.interval, interval < 5 {
                report.problems.append(CheckProblem(.warning, "interval", "interval=\(Int(interval)) reruns the whole script every \(Int(interval)) s; for data from a CLI or the network 30 to 300 s is plenty. Animate in a long-running script instead."))
            }
        }

        // 3. Look at it: the drawing in every theme, as a board shows it.
        if let program = host.program.0 {
            report.program = program.json
            let fonts = RenderContext(theme: theme).fonts
            report.problems += WidgetLint.check(program, fonts: fonts)
            let plain = Canvas(width: Display.width, height: Display.height)
            HUD.background(plain, RenderContext(theme: theme))
            let drawn = render(host, theme: theme)
            let changed = differingPixels(plain.bitmap, drawn)
            if changed < Display.width * Display.height / 70 {
                report.problems.append(CheckProblem(.error, "blank", "The page is (nearly) empty: only \(changed) pixels differ from the bare background."))
            }
            report.fullFrameBytes = FrameEncoder.encodedSize(of: drawn)
            if report.fullFrameBytes > budgetBytes {
                report.problems.append(CheckProblem(.error, "budget", String(format: "A full repaint is %.1f KB; the link budget is 45 KB. Use flat colour and fewer gradients, images and painted panels.", Double(report.fullFrameBytes) / 1000)))
            } else if report.fullFrameBytes > heavyBytes {
                report.problems.append(CheckProblem(.warning, "budget", String(format: "A full repaint is %.1f KB, close to the 45 KB budget.", Double(report.fullFrameBytes) / 1000)))
            }
        }
        for t in options.themes { report.renders.append((t.name.lowercased(), render(host, theme: t))) }

        // 4. Touch it: a tap must not break it.
        if options.touch, report.firstFrame != nil, !report.problems.contains(where: { $0.severity == .error && ["crash", "exit", "timeout", "output"].contains($0.code) }),
           deadline.timeIntervalSinceNow > 4 {
            report.touch = tap(host, program: host.program.0, spec: spec, until: deadline, into: &report)
        }

        report.stderr = host.stderrTail
        report.seconds = Date().timeIntervalSince(started)
        return report
    }

    static func failureCode(_ error: WidgetError?) -> String {
        switch error {
        case .exited?, .signalled?: return "crash"
        case .timeout?: return "timeout"
        case .noOutput?: return "no-frame"
        case .badOutput?: return "output"
        case .runaway?: return "runaway"
        case .noInterpreter?, .launch?: return "start"
        default: return "failed"
        }
    }

    /// The page in a theme, exactly as a board would draw it.
    static func render(_ host: WidgetHost, theme: Theme) -> Bitmap {
        let deck = Deck(screens: [WidgetScreen(host: host, boardID: "check")], theme: theme)
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.render(into: canvas, time: 1, date: Date())
        return canvas.bitmap
    }

    static func differingPixels(_ a: Bitmap, _ b: Bitmap) -> Int {
        guard a.width == b.width, a.height == b.height else { return a.width * a.height }
        var n = 0
        for i in 0..<a.pixels.count where a.pixels[i] != b.pixels[i] { n += 1 }
        return n
    }

    /// Watches a running widget: frames per second and what they cost on the link.
    static func measureAnimation(_ host: WidgetHost, theme: Theme, seconds: Double, into report: inout WidgetCheckReport) {
        guard seconds > 0.5 else { return }
        let encoder = FrameEncoder()
        _ = encoder.encodeFrame(render(host, theme: theme), seq: 0)
        let startFrames = host.snapshot.frames
        var lastVersion = host.program.1
        var bytes = 0
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
            usleep(50_000)
            let version = host.program.1
            guard version != lastVersion else { continue }
            lastVersion = version
            bytes += encoder.encodeFrame(render(host, theme: theme), seq: 0)?.bytes.count ?? 0
        }
        let elapsed = Date().timeIntervalSince(start)
        let frames = host.snapshot.frames - startFrames
        report.framesPerSecond = Double(frames) / elapsed
        report.bytesPerSecond = Double(bytes) / elapsed
        if let fps = report.framesPerSecond, fps > 15 {
            report.problems.append(CheckProblem(.warning, "frame-rate", String(format: "It prints %.0f frames a second; the board shows about 10. Animate at 10 or fewer.", fps)))
        }
        if let bps = report.bytesPerSecond, bps > animationBudget {
            report.problems.append(CheckProblem(.error, "budget", String(format: "Animating costs %.1f KB/s on the link; the budget is 30 KB/s. Animate something small (a dot, a number), not the whole page.", bps / 1000)))
        }
    }

    /// Taps the first button (or the middle of the page) and sees that the
    /// widget survives: a running one keeps running, one that exits runs
    /// again and draws.
    static func tap(_ host: WidgetHost, program: DrawProgram?, spec: WidgetSpec, until deadline: Date, into report: inout WidgetCheckReport) -> String {
        var point = Point(160, 130)
        if let program, let button = program.commands.lazy.compactMap({ c -> Rect? in if case .button(let r, _, _) = c { return r } else { return nil } }).first {
            point = Point(button.midX, button.midY)
        }
        let before = host.snapshot
        let errorBefore = host.lastError
        let event: JSONValue = .object([("type", .string("tap")), ("x", JSONValue(point.x)), ("y", JSONValue(point.y)), ("board", .string("check")), ("t", .number(1))])
        host.send(touch: event)
        let by = min(deadline, Date().addingTimeInterval(spec.interval != nil || !report.keepsRunning ? min(spec.timeout, 12) : 1.5))
        while Date() < by {
            usleep(50_000)
            if host.snapshot.runs > before.runs, case .waiting = host.state { break }
        }
        let after = host.snapshot
        if case .failed(let message, _) = host.state, host.lastError != errorBefore || errorBefore == nil {
            if case .reported? = host.lastError {
                return "tap at \(point.x),\(point.y): it showed its error page"
            }
            report.problems.append(CheckProblem(.error, "touch", "A tap at \(point.x),\(point.y) broke it: \(message)"))
            return "tap at \(point.x),\(point.y): failed"
        }
        if after.runs > before.runs { return "tap at \(point.x),\(point.y): ran again and drew \(after.frames - before.frames) frame(s)" }
        if after.frames > before.frames { return "tap at \(point.x),\(point.y): redrew" }
        return "tap at \(point.x),\(point.y): no visible change (fine for a page that does not use taps)"
    }
}
