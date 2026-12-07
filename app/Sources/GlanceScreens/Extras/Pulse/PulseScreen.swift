import Foundation
import GlanceCockpit
import GlanceCore

/// The voltage of one heartbeat `t` seconds after it starts: P wave, QRS
/// complex and T wave with real-world timing (so a faster heart rate packs
/// beats closer, not thinner). Returns about -0.35...1, 1 at the R peak.
public func heartbeat(seconds t: Double) -> Double {
    func bump(_ center: Double, _ width: Double, _ height: Double) -> Double {
        let d = (t - center) / width
        return height * exp(-d * d)
    }
    return bump(0.07, 0.025, 0.12) - bump(0.150, 0.010, 0.15) + bump(0.172, 0.011, 1.0)
        - bump(0.195, 0.012, 0.35) + bump(0.36, 0.045, 0.25)
}

/// What the pulse monitor reads at one moment.
public struct PulseReading: Equatable {
    public var tokensPerSecond: Double
    public var running: Int
    public var waiting: Int
    public var cpu: Double
    public var networkDown: Double

    public init(tokensPerSecond: Double = 0, running: Int = 0, waiting: Int = 0, cpu: Double = 0, networkDown: Double = 0) {
        self.tokensPerSecond = tokensPerSecond
        self.running = running
        self.waiting = waiting
        self.cpu = cpu
        self.networkDown = networkDown
    }

    /// The agents' "heart rate": resting at 48 with any agent running,
    /// rising with token throughput, capped at 180. Zero means flatline.
    public var beatsPerMinute: Double {
        guard running > 0 || tokensPerSecond > 0.5 else { return 0 }
        return min(180, 48 + 12 * tokensPerSecond.squareRoot())
    }
}

/// Agent pulse monitor, styled after a bedside patient monitor: three
/// traces drawn by a sweeping cursor with an erase bar ahead of it, so
/// each frame changes only a few columns (the reason real monitors work
/// this way is the same reason it fits a slow serial link).
///
/// - ECG: the agents' heartbeat. Rate follows token throughput; with no
///   agent running the line goes flat.
/// - LOAD: host CPU.
/// - NET: download rate, on a log scale.
public final class PulseScreen: Screen {
    public let id = "pulse"
    public let title = "PULSE"
    public let framesPerSecond = 12

    private let cockpit: CockpitStore?
    private let system: SystemStatsSource?
    static let traceRect = Rect(4, 26, 236, 196)
    static let speed = 48.0  // pixels per second
    static let gap = 10  // erase bar width

    private var reading = PulseReading()
    private var readAt = -Double.infinity
    private var cpuNow = 0.0, cpuThen = 0.0
    private var netNow = 0.0, netThen = 0.0
    /// Trace span (top, bottom y) per column per lane, nil where erased.
    private var lanes: [[ClosedRange<Int>?]]
    private var cursor = 0  // next column to write
    private var lastTime: Double?
    private var sinceBeat = 0.0

    public init(cockpit: CockpitStore?, system: SystemStatsSource?) {
        self.cockpit = cockpit
        self.system = system
        lanes = Array(repeating: Array(repeating: nil, count: PulseScreen.traceRect.w), count: 3)
    }

    static func laneRect(_ i: Int) -> Rect {
        let h = traceRect.h / 3
        return Rect(traceRect.x, traceRect.y + i * h, traceRect.w, h)
    }

    private func sample(at time: Double) {
        guard time - readAt >= 1 || time < readAt else { return }
        readAt = time
        var r = PulseReading()
        if let state = cockpit?.state {
            r.tokensPerSecond = state.tokensPerSecondNow
            r.running = state.runningCount
            r.waiting = state.attentionCount
        }
        if let s = system?.sample() {
            r.cpu = s.cpu
            r.networkDown = s.networkDown
        }
        reading = r
        cpuThen = cpuNow
        cpuNow = r.cpu
        netThen = netNow
        netNow = PulseScreen.netLevel(r.networkDown)
    }

    /// 0...1 on a log scale from 1 KB/s to 100 MB/s.
    static func netLevel(_ bytesPerSecond: Double) -> Double {
        max(0, min(1, log10(max(1, bytesPerSecond / 1000)) / 5))
    }

    /// Writes trace columns up to `time`.
    func advance(to time: Double) {
        sample(at: time)
        guard let last = lastTime else {
            lastTime = time
            return
        }
        if time < last {
            lastTime = time
            return
        }
        let columns = Int((time - last) * PulseScreen.speed)
        guard columns > 0 else { return }
        lastTime = last + Double(columns) / PulseScreen.speed
        let w = PulseScreen.traceRect.w
        let bpm = reading.beatsPerMinute
        let dt = 1 / PulseScreen.speed
        for k in 0..<min(columns, w) {
            let t = lastTime! - Double(columns - 1 - k) * dt
            let blend = max(0, min(1, t - readAt + 1))
            // ECG: sampled eight times per column and drawn as the span
            // covered, so the narrow R spike is never missed.
            var lo = 0.0, hi = 0.0
            if bpm > 0 {
                let interval = 60 / bpm
                lo = .infinity
                hi = -.infinity
                for sub in 0..<8 {
                    var s = sinceBeat + Double(sub) * dt / 8
                    if s >= interval { s -= interval }
                    let v = heartbeat(seconds: s)
                    lo = min(lo, v)
                    hi = max(hi, v)
                }
                sinceBeat += dt
                if sinceBeat >= interval { sinceBeat -= interval }
            }
            // CPU: a pleth-like wave riding the load level.
            let cpu = cpuThen + (cpuNow - cpuThen) * blend + 0.06 * sin(t * 2 * .pi * 1.3)
            let net = netThen + (netNow - netThen) * blend + 0.03 * sin(t * 9)
            let spans: [(Double, Double)] = [((lo + 0.35) / 1.35, (hi + 0.35) / 1.35), (cpu, cpu), (net, net)]
            for lane in 0..<3 {
                let r = PulseScreen.laneRect(lane).inset(dx: 0, dy: 8)
                func y(_ v: Double) -> Int { r.maxY - 1 - Int((max(0, min(1, v)) * Double(r.h - 1)).rounded()) }
                lanes[lane][cursor] = y(spans[lane].1)...y(spans[lane].0)
            }
            // The erase bar ahead of the cursor.
            for g in 1...PulseScreen.gap {
                for lane in 0..<3 { lanes[lane][(cursor + g) % w] = nil }
            }
            cursor = (cursor + 1) % w
        }
    }

    /// Fills one whole sweep at once (previews and the simulator).
    public func warmUp(at time: Double) {
        sample(at: time)
        lastTime = time - Double(PulseScreen.traceRect.w - PulseScreen.gap) / PulseScreen.speed
        cpuThen = cpuNow
        netThen = netNow
        advance(to: time)
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        advance(to: context.time)
        let theme = context.theme
        let fonts = context.fonts
        HUD.background(canvas, context)
        let status = reading.running > 0 ? "\(reading.running) AGENT\(reading.running == 1 ? "" : "S") LIVE" : "NO AGENTS LIVE"
        HUD.header(canvas, context, title: "Pulse", trailing: status)

        let colors = [theme.ok, theme.accent, theme.accent2]
        let names = ["ECG · AGENTS", "LOAD · CPU", "NET · DOWN"]
        for lane in 0..<3 {
            let r = PulseScreen.laneRect(lane)
            // Faint graticule, flat colour.
            XKit.dashes(canvas, y: r.maxY - 1, from: r.x, to: r.maxX, theme.edge.faded(0.6), on: 1, off: 3)
            canvas.text(names[lane], at: Point(r.x + 2, r.y + 1), font: fonts.tiny, colors[lane].faded(0.7))
            var prev: ClosedRange<Int>?
            for x in 0..<r.w {
                guard var span = lanes[lane][x] else {
                    prev = nil
                    continue
                }
                // Join to the previous column so steep edges stay connected.
                if let prev {
                    span = min(span.lowerBound, prev.upperBound)...max(span.upperBound, prev.lowerBound)
                }
                canvas.fill(Rect(r.x + x, span.lowerBound, 2, span.count + 1), colors[lane])
                prev = lanes[lane][x]
            }
            // Bright dot at the write head.
            let head = (cursor - 1 + r.w) % r.w
            if let span = lanes[lane][head] {
                canvas.fill(Rect(r.x + head - 1, span.lowerBound - 1, 4, 4), colors[lane].mixed(with: .white, 0.6))
            }
        }

        // Numeric column.
        let col = Rect(244, 26, 72, 196)
        let flat = reading.beatsPerMinute == 0
        let lane0 = PulseScreen.laneRect(0)
        HUD.readout(canvas, context, at: Point(col.maxX, lane0.y + 2), value: flat ? "--" : Format.tokens(reading.tokensPerSecond), label: nil, tone: .ok, size: .small, align: .right)
        canvas.text("TOK/S", at: Point(col.maxX, lane0.y + 32), font: fonts.tiny, theme.textDim, align: .right)
        canvas.text(flat ? "FLATLINE" : String(format: "%.0f BPM", reading.beatsPerMinute), at: Point(col.maxX, lane0.y + 44), font: fonts.tiny, flat ? theme.textDim : theme.ok, align: .right)
        if reading.waiting > 0 {
            // Alarm: flashes once a second, like a monitor asking for a nurse.
            let on = Int(context.time) % 2 == 0
            let r = Rect(col.x + 4, lane0.y + 54, col.w - 4, 11)
            canvas.fillChamfered(r, cut: 3, on ? theme.warn : theme.warn.faded(0.25))
            canvas.text("\(reading.waiting) NEED YOU", at: Point(r.midX, r.y + 2), font: fonts.tiny, on ? theme.background : theme.warn, align: .center)
        }
        let lane1 = PulseScreen.laneRect(1)
        HUD.readout(canvas, context, at: Point(col.maxX, lane1.y + 2), value: "\(Int((reading.cpu * 100).rounded()))", unit: "%", tone: .accent, size: .small, align: .right)
        canvas.text("CPU", at: Point(col.maxX, lane1.y + 32), font: fonts.tiny, theme.textDim, align: .right)
        let lane2 = PulseScreen.laneRect(2)
        canvas.text(XFormat.bytes(reading.networkDown) + "/s", at: Point(col.maxX, lane2.y + 6), font: fonts.heading, theme.accent2, align: .right)
        canvas.text("DOWN", at: Point(col.maxX, lane2.y + 32), font: fonts.tiny, theme.textDim, align: .right)
        canvas.fill(Rect(col.x, col.y, 1, col.h), theme.edge)
    }
}
