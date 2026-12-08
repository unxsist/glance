import Foundation
import GlanceCockpit
import GlanceCore

/// The pulse monitor stretched over the wall: one heartbeat trace written
/// by a sweeping cursor from the first board to the last, passing behind
/// the bezels at the speed it crosses the glass, so the boards read as one
/// long monitor. The beat follows the agents' token throughput (see
/// `PulseReading`); below it run the host's load and network.
///
/// Like the single-board page it only changes the few columns under the
/// cursor each frame, which is what makes a moving trace this long cheap.
/// With several rows of boards the trace runs along each row in turn.
public final class WallPulseScreen: WallScreen {
    public let id = "wall-pulse"
    public let title = "PULSE"
    public let framesPerSecond = 12

    private let cockpit: CockpitStore?
    private let system: SystemStatsSource?
    private var geometry: WallGeometry?
    /// Pixels per second the cursor moves.
    public static let speed = 110.0
    static let erase = 18

    private var reading = PulseReading()
    private var readAt = -Double.infinity
    private var cpuNow = 0.0, cpuThen = 0.0
    private var netNow = 0.0, netThen = 0.0
    /// Per lane, per column of the whole strip: the span covered, 0...1.
    private var lanes: [[(lo: Double, hi: Double)?]] = [[], [], []]
    private var cursor = 0
    private var lastTime: Double?
    private var sinceBeat = 0.0
    private var bands: [Rect] = []

    public init(cockpit: CockpitStore?, system: SystemStatsSource?) {
        self.cockpit = cockpit
        self.system = system
    }

    public func arrange(_ geometry: WallGeometry) {
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        bands = WallKit.rowBands(geometry)
        let length = bands.reduce(0) { $0 + $1.w }
        lanes = Array(repeating: Array(repeating: nil, count: length), count: 3)
        cursor = 0
        lastTime = nil
    }

    private var length: Int { lanes[0].count }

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

    func advance(to time: Double) {
        sample(at: time)
        guard length > 0 else { return }
        guard let last = lastTime, time >= last else {
            lastTime = time
            return
        }
        let dt = 1 / WallPulseScreen.speed
        let columns = Int((time - last) * WallPulseScreen.speed)
        guard columns > 0 else { return }
        lastTime = last + Double(columns) * dt
        let bpm = reading.beatsPerMinute
        for k in 0..<min(columns, length) {
            let t = lastTime! - Double(columns - 1 - k) * dt
            let blend = max(0, min(1, t - readAt + 1))
            var lo = 0.35 / 1.35, hi = 0.35 / 1.35
            if bpm > 0 {
                let interval = 60 / bpm
                var a = Double.infinity, b = -Double.infinity
                for sub in 0..<6 {
                    var s = sinceBeat + Double(sub) * dt / 6
                    if s >= interval { s -= interval }
                    let v = heartbeat(seconds: s)
                    a = min(a, v)
                    b = max(b, v)
                }
                lo = (a + 0.35) / 1.35
                hi = (b + 0.35) / 1.35
                sinceBeat += dt
                if sinceBeat >= interval { sinceBeat -= interval }
            }
            let cpu = cpuThen + (cpuNow - cpuThen) * blend + 0.08 * sin(t * 2 * .pi * 1.1)
            let net = netThen + (netNow - netThen) * blend + 0.05 * sin(t * 7)
            lanes[0][cursor] = (lo, hi)
            lanes[1][cursor] = (cpu, cpu)
            lanes[2][cursor] = (net, net)
            for g in 1...WallPulseScreen.erase {
                for lane in 0..<3 { lanes[lane][(cursor + g) % length] = nil }
            }
            cursor = (cursor + 1) % length
        }
    }

    /// Fills the whole strip at once (previews and the simulator).
    public func warmUp(at time: Double) {
        sample(at: time)
        cpuThen = cpuNow
        netThen = netNow
        lastTime = time - Double(max(0, length - WallPulseScreen.erase)) / WallPulseScreen.speed
        advance(to: time)
    }

    /// Strip column -> (band, x on the canvas).
    private func place(_ column: Int) -> (Rect, Int)? {
        var c = column
        for b in bands {
            if c < b.w { return (b, b.x + c) }
            c -= b.w
        }
        return nil
    }

    static func lane(_ i: Int, in band: Rect) -> Rect {
        switch i {
        case 0: return Rect(band.x, band.y + 34, band.w, 128)
        case 1: return Rect(band.x, band.y + 166, band.w, 34)
        default: return Rect(band.x, band.y + 202, band.w, 32)
        }
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        advance(to: context.time)
        guard let g = geometry else { return }
        let theme = context.theme, fonts = context.fonts
        canvas.clear(theme.background)
        for band in bands { _ = HUD.frame(canvas, context, "backplate", band, tone: .dim) }
        let colors = [theme.ok, theme.accent, theme.accent2]

        // Graticule: dashed baselines the full length of each row.
        for band in bands {
            for i in 0..<3 {
                let r = WallPulseScreen.lane(i, in: band)
                XKit.dashes(canvas, y: r.maxY - 1, from: r.x + 8, to: r.maxX - 8, theme.edge.faded(0.55), on: 1, off: 3)
            }
        }

        // Traces, joined column to column so steep edges stay connected.
        for lane in 0..<3 {
            var prev: (Int, Int)?
            var prevBand: Rect?
            for column in 0..<length {
                guard let span = lanes[lane][column], let (band, x) = place(column) else { prev = nil; continue }
                if band != prevBand { prev = nil; prevBand = band }
                let r = WallPulseScreen.lane(lane, in: band).inset(dx: 0, dy: lane == 0 ? 6 : 4)
                func y(_ v: Double) -> Int { r.maxY - 1 - Int((max(0, min(1, v)) * Double(r.h - 1)).rounded()) }
                var top = y(span.hi), bottom = y(span.lo)
                if let prev { top = min(top, prev.1); bottom = max(bottom, prev.0) }
                canvas.fill(Rect(x, top, lane == 0 ? 3 : 2, bottom - top + 1), colors[lane])
                prev = (y(span.hi), y(span.lo))
            }
            // Bright head where the cursor writes.
            let head = (cursor - 1 + length) % max(1, length)
            if let span = lanes[lane][head], let (band, x) = place(head) {
                let r = WallPulseScreen.lane(lane, in: band).inset(dx: 0, dy: lane == 0 ? 6 : 4)
                let y = r.maxY - 1 - Int((max(0, min(1, span.hi)) * Double(r.h - 1)).rounded())
                canvas.fill(Rect(x - 2, y - 2, 6, 6), colors[lane].mixed(with: .white, 0.6))
            }
        }

        readouts(canvas, context, g, colors)
        _ = fonts
    }

    /// A header strip on each board: what the lanes are, and the numbers.
    private func readouts(_ canvas: Canvas, _ context: RenderContext, _ g: WallGeometry, _ colors: [Color]) {
        let theme = context.theme, fonts = context.fonts
        let flat = reading.beatsPerMinute == 0
        var items: [(String, String, Color)] = [
            ("ECG · AGENTS", flat ? "FLATLINE" : String(format: "%.0f BPM", reading.beatsPerMinute), colors[0]),
            ("TOKENS", flat ? "--" : Format.tokens(reading.tokensPerSecond) + " TOK/S", colors[0]),
            ("LOAD · CPU", "\(Int((reading.cpu * 100).rounded()))%", colors[1]),
            ("NET · DOWN", XFormat.bytes(reading.networkDown) + "/S", colors[2]),
        ]
        let screens = g.boards.compactMap { g.screens[$0] }
        if screens.count < items.count {
            // Fewer boards than readouts: pair them up.
            items = [items[0], items[2], items[3]]
        }
        for (i, r) in screens.enumerated() {
            let item = items[min(i, items.count - 1)]
            if i >= items.count { continue }
            canvas.text(item.0, at: Point(r.x + 22, r.y + 12), font: fonts.tiny, item.2.faded(0.75))
            canvas.text(item.1, at: Point(r.maxX - 24, r.y + 8), font: fonts.title, item.2, align: .right)
        }
        if reading.waiting > 0, let last = screens.last {
            let on = Int(context.time) % 2 == 0
            let chip = Rect(last.maxX - 120, last.y + 166 - 16, 96, 13)
            canvas.fillChamfered(chip, cut: 3, on ? theme.warn : theme.warn.faded(0.25))
            canvas.text("\(reading.waiting) NEED YOU", at: Point(chip.midX, chip.y + 3), font: fonts.tiny, on ? theme.background : theme.warn, align: .center)
        }
    }
}
