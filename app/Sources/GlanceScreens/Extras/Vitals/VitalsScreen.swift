import Foundation
import GlanceCore

/// Rolling vitals of the host: the latest sample plus short histories.
/// Fed once a second by `VitalsScreen`; separate so it can be tested.
public struct VitalsHistory {
    public private(set) var latest = SystemSample()
    private(set) var cpu = History(capacity: 60)
    private(set) var memory = History(capacity: 60)
    private(set) var down = History(capacity: 60)
    private(set) var up = History(capacity: 60)
    public private(set) var count = 0

    public init() {}

    public mutating func add(_ s: SystemSample) {
        latest = s
        cpu.append(s.cpu)
        memory.append(s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) : 0)
        down.append(s.networkDown)
        up.append(s.networkUp)
        count += 1
    }

    /// Shared full scale for the two network charts, so up and down compare.
    public var networkScale: Double { Swift.max(down.max, up.max, 16 * 1024) }
}

/// The host machine: per-core CPU, memory, network down and up with a short
/// history, battery, load, uptime and hostname.
public final class VitalsScreen: Screen {
    public let id = "vitals"
    public let title = "VITALS"
    public let framesPerSecond = 1
    private let source: SystemStatsSource
    public private(set) var history = VitalsHistory()
    private var lastSample = -Double.infinity

    public init(source: SystemStatsSource) {
        self.source = source
    }

    /// Takes `count` samples now, so charts start full (simulator, previews).
    public func warmUp(_ count: Int) {
        for _ in 0..<count { history.add(source.sample()) }
    }

    func refresh(at time: Double) {
        guard time - lastSample >= 0.95 || time < lastSample else { return }
        lastSample = time
        history.add(source.sample())
    }

    static func loadTone(_ v: Double) -> HUD.Tone { v >= 0.85 ? .danger : (v >= 0.6 ? .warn : .ok) }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        refresh(at: context.time)
        let theme = context.theme
        let fonts = context.fonts
        let s = history.latest
        HUD.background(canvas, context)
        let host = s.hostname.isEmpty ? "Vitals" : s.hostname
        var area = HUD.header(canvas, context, title: host, trailing: "UP " + XFormat.duration(s.uptime).uppercased()).inset(dx: 5, dy: 4)
        _ = area.sliceBottom(4)

        var top = area.sliceTop(110)
        _ = area.sliceTop(4)
        let leftW = 152

        // CPU: overall, load, one bar per core.
        let cpuPanel = HUD.panel(canvas, context, top.sliceLeft(leftW), title: "cpu · \(s.cores.count) cores", tone: VitalsScreen.loadTone(s.cpu))
        HUD.readout(canvas, context, at: Point(cpuPanel.x, cpuPanel.y - 2), value: "\(Int((s.cpu * 100).rounded()))", unit: "%", tone: VitalsScreen.loadTone(s.cpu), size: .small)
        canvas.text("LOAD", at: Point(cpuPanel.maxX - 2, cpuPanel.y), font: fonts.tiny, theme.textDim, align: .right)
        canvas.text(String(format: "%.2f", s.loadAverage), at: Point(cpuPanel.maxX - 2, cpuPanel.y + 9), font: fonts.labelBold, theme.text, align: .right)
        let coresRect = Rect(cpuPanel.x, cpuPanel.y + 30, cpuPanel.w, cpuPanel.maxY - cpuPanel.y - 30)
        drawCores(canvas, context, coresRect, cores: s.cores)

        // Network: down and up, each a number over a chart on a shared scale.
        _ = top.sliceLeft(4)
        let net = HUD.panel(canvas, context, top, title: "network")
        let scale = history.networkScale
        let half = (net.h - 2) / 2
        for (i, item) in [("down", s.networkDown, history.down, HUD.Tone.accent), ("up", s.networkUp, history.up, .accent2)].enumerated() {
            let r = Rect(net.x, net.y + i * (half + 2), net.w, half)
            HUD.icon(canvas, context, "network", at: Point(r.x, r.y + 1), size: 16, tone: item.3)
            canvas.text(item.0.uppercased(), at: Point(r.x + 19, r.y + 5), font: fonts.tiny, theme.textDim)
            canvas.text(XFormat.bytes(item.1) + "/s", at: Point(r.maxX - 2, r.y + 1), font: fonts.labelBold, item.3.color(theme), align: .right)
            HUD.sparkline(canvas, context, Rect(r.x, r.y + 19, r.w, r.h - 19), values: item.2.padded, tone: item.3, maxValue: scale)
        }

        // Memory.
        var bottom = area
        let memPanel = HUD.panel(canvas, context, bottom.sliceLeft(leftW), title: "memory")
        let memFraction = s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) : 0
        HUD.readout(canvas, context, at: Point(memPanel.x, memPanel.y - 2), value: "\(Int((memFraction * 100).rounded()))", unit: "%", tone: VitalsScreen.loadTone(memFraction), size: .small)
        canvas.text(XFormat.bytes(Double(s.memoryUsed)), at: Point(memPanel.maxX - 2, memPanel.y), font: fonts.labelBold, theme.text, align: .right)
        canvas.text("OF " + XFormat.bytes(Double(s.memoryTotal)), at: Point(memPanel.maxX - 2, memPanel.y + 16), font: fonts.tiny, theme.textDim, align: .right)
        HUD.bar(canvas, context, Rect(memPanel.x, memPanel.y + 30, memPanel.w, 12), value: memFraction, tone: VitalsScreen.loadTone(memFraction), segments: 24)
        HUD.sparkline(canvas, context, Rect(memPanel.x, memPanel.y + 46, memPanel.w, memPanel.maxY - memPanel.y - 46), values: history.memory.padded, tone: .dim, maxValue: 1)

        // Power and the machine.
        _ = bottom.sliceLeft(4)
        let power = HUD.panel(canvas, context, bottom, title: "power")
        if let level = s.battery {
            let tone: HUD.Tone = s.charging == true ? .ok : (level < 0.2 ? .danger : (level < 0.4 ? .warn : .accent))
            HUD.icon(canvas, context, "battery", at: Point(power.x, power.y), size: 24, tone: tone)
            HUD.readout(canvas, context, at: Point(power.x + 28, power.y - 1), value: "\(Int((level * 100).rounded()))", unit: "%", tone: tone, size: .small)
            if s.charging == true { HUD.icon(canvas, context, "bolt", at: Point(power.maxX - 18, power.y + 4), size: 16, tone: .ok) }
            HUD.bar(canvas, context, Rect(power.x, power.y + 29, power.w, 6), value: level, tone: tone, segments: 10)
        } else {
            HUD.icon(canvas, context, "bolt", at: Point(power.x, power.y), size: 24, tone: .ok)
            canvas.text("MAINS", at: Point(power.x + 30, power.y + 1), font: fonts.heading, theme.ok)
            canvas.text("NO BATTERY", at: Point(power.x + 30, power.y + 22), font: fonts.tiny, theme.textDim)
        }
        let statY = power.y + 40
        canvas.text("UPTIME", at: Point(power.x, statY), font: fonts.tiny, theme.textDim)
        canvas.text(XFormat.duration(s.uptime), at: Point(power.x, statY + 9), font: fonts.labelBold, theme.accent)
        canvas.text("LOAD/CORE", at: Point(power.maxX - 2, statY), font: fonts.tiny, theme.textDim, align: .right)
        let perCore = s.cores.isEmpty ? s.loadAverage : s.loadAverage / Double(s.cores.count)
        canvas.text(String(format: "%.2f", perCore), at: Point(power.maxX - 2, statY + 9), font: fonts.labelBold, VitalsScreen.loadTone(perCore).color(theme), align: .right)
    }

    /// One vertical bar per core; machines with many cores get thinner bars.
    private func drawCores(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, cores: [Double]) {
        let theme = context.theme
        guard !cores.isEmpty else { return }
        // More than 32 cores: show the busiest 32 is misleading, so average neighbours.
        var values = cores
        while values.count > 32 {
            values = stride(from: 0, to: values.count, by: 2).map { i in (values[i] + (i + 1 < values.count ? values[i + 1] : values[i])) / 2 }
        }
        let gap = values.count > 16 ? 1 : 2
        let barW = max(1, (rect.w - gap * (values.count - 1)) / values.count)
        let used = values.count * barW + gap * (values.count - 1)
        var x = rect.x + (rect.w - used) / 2
        let segH = 3
        let segments = max(1, (rect.h + 1) / (segH + 1))
        for v in values {
            let lit = Int((max(0, min(1, v)) * Double(segments)).rounded())
            for j in 0..<segments {
                let y = rect.maxY - (j + 1) * (segH + 1) + 1
                let frac = Double(j) / Double(segments)
                let color: Color
                if j < lit {
                    color = frac >= 0.85 ? theme.danger : (frac >= 0.6 ? theme.warn : theme.ok)
                } else {
                    color = theme.edge.faded(0.45)
                }
                canvas.fill(Rect(x, y, barW, segH), color)
            }
            x += barW + gap
        }
    }
}
