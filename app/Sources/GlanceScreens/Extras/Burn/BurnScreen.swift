import Foundation
import GlanceCockpit
import GlanceCore

/// The numbers behind the burn page, computed from one cockpit state.
public struct BurnSummary: Equatable {
    public struct Spender: Equatable {
        public var ref: SessionRef
        public var title: String
        public var project: String
        public var cost: Double
        /// Share of the total spend, 0...1.
        public var share: Double
        public var running: Bool
    }

    /// Dollars per hour now (about a five-minute average).
    public var rateNow: Double
    /// Dollars per hour for each minute of the last hour, oldest first.
    public var history: [Double]
    /// Highest minute of the last hour, in dollars per hour.
    public var peak: Double
    /// Dollars spent in the last hour.
    public var lastHour: Double
    /// Dollars across every session the cockpit knows.
    public var total: Double
    /// Output tokens per second now, and two minutes of history.
    public var tokensPerSecond: Double
    public var tokenHistory: [Double]
    /// Top-level sessions by cost (subagents folded into their parent),
    /// most expensive first.
    public var spenders: [Spender]
    /// The gauge's full scale: a round number above the rate and the peak.
    public var gaugeMax: Double

    public init(_ state: CockpitState, top: Int = 3) {
        rateNow = state.costPerHourNow
        history = state.costBurnPerHour
        peak = history.max() ?? 0
        lastHour = state.costLastHour
        total = state.totalCost
        tokensPerSecond = state.tokensPerSecondNow
        tokenHistory = state.tokensPerSecond
        gaugeMax = BurnSummary.niceCeiling(max(rateNow, peak, 1))

        // Fold subagent cost into the top-level session that spawned it.
        var byRoot: [SessionRef: Double] = [:]
        for s in state.sessions.values {
            var root = s
            var hops = 0
            while let parent = root.parentID, let p = state.sessions[SessionRef(host: root.host, id: parent)], hops < 16 {
                root = p
                hops += 1
            }
            byRoot[root.ref, default: 0] += s.cost
        }
        let sum = byRoot.values.reduce(0, +)
        spenders = byRoot
            .filter { $0.value > 0 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.description < $1.key.description }
            .prefix(top)
            .compactMap { ref, cost in
                guard let s = state.sessions[ref] else { return nil }
                return Spender(
                    ref: ref, title: s.displayTitle, project: s.projectName, cost: cost,
                    share: sum > 0 ? cost / sum : 0, running: state.rollup(s).isRunning
                )
            }
    }

    /// What a full day at the current rate would cost.
    public var dayPace: Double { rateNow * 24 }

    /// The smallest of 1, 2, 2.5, 5 times a power of ten at or above `value`.
    public static func niceCeiling(_ value: Double) -> Double {
        guard value > 0, value.isFinite else { return 1 }
        let magnitude = pow(10, (log10(value)).rounded(.down))
        for step in [1.0, 2, 2.5, 5, 10] where step * magnitude >= value * (1 - 1e-9) {
            return step * magnitude
        }
        return 10 * magnitude
    }
}

/// What the agents cost: burn-rate gauge, the last hour as a chart, token
/// throughput, the running total and the top spenders.
public final class BurnScreen: Screen {
    public let id = "burn"
    public let title = "BURN"
    public let framesPerSecond = 1
    private let cockpit: CockpitStore

    public init(cockpit: CockpitStore) {
        self.cockpit = cockpit
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        let fonts = context.fonts
        let b = BurnSummary(cockpit.state)
        HUD.background(canvas, context)
        var area = HUD.header(canvas, context, title: "Burn", trailing: "TOTAL " + Format.cost(b.total)).inset(dx: 5, dy: 4)
        _ = area.sliceBottom(4)  // page dots

        // Top band: gauge on the left, stats on the right.
        var band = area.sliceTop(92)
        let gaugePanel = HUD.panel(canvas, context, band.sliceLeft(112), title: "$ / hour", tone: .accent2, highlighted: b.rateNow > 0.005)
        let tone: HUD.Tone = b.rateNow >= b.gaugeMax * 0.8 ? .danger : (b.rateNow >= b.gaugeMax * 0.5 ? .warn : .accent2)
        let gc = Point(gaugePanel.midX, gaugePanel.y + 36)
        HUD.gauge(canvas, context, center: gc, radius: 30, value: b.rateNow / b.gaugeMax, tone: tone, thickness: 6)
        canvas.text(Format.cost(b.rateNow), at: Point(gc.x, gc.y - 9), font: fonts.heading, theme.text, align: .center)
        canvas.text("MAX " + Format.cost(b.gaugeMax), at: Point(gc.x, gc.y + 17), font: fonts.tiny, theme.textDim, align: .center)
        _ = band.sliceLeft(4)

        let stats = HUD.panel(canvas, context, band, title: "throughput")
        let colW = stats.w / 2
        HUD.stat(canvas, context, at: Point(stats.x + 2, stats.y), label: "tokens / s", value: Format.tokens(b.tokensPerSecond), tone: .ok)
        HUD.stat(canvas, context, at: Point(stats.x + colW + 2, stats.y), label: "last hour", value: Format.cost(b.lastHour), tone: .accent)
        HUD.sparkline(canvas, context, Rect(stats.x + 2, stats.y + 34, colW - 10, stats.maxY - stats.y - 34), values: Array(b.tokenHistory.suffix(30)), tone: .ok)
        HUD.stat(canvas, context, at: Point(stats.x + colW + 2, stats.y + 36), label: "day pace", value: Format.cost(b.dayPace), tone: .warn)

        // The last hour, one bar per minute.
        _ = area.sliceTop(3)
        let chartPanel = HUD.panel(canvas, context, area.sliceTop(50), title: "last 60 min · peak " + Format.cost(b.peak) + "/h")
        let chart = chartPanel.inset(dx: 2, dy: 1)
        XKit.dashes(canvas, y: chart.y, from: chart.x, to: chart.maxX, theme.edge)
        XKit.bars(canvas, chart, values: b.history, maxValue: max(b.peak, 0.01), theme.accent2.faded(0.55), cap: theme.accent2)
        canvas.fill(Rect(chart.x, chart.maxY, chart.w, 1), theme.edge)
        if b.peak <= 0 {
            canvas.text("NO SPEND IN THE LAST HOUR", at: Point(chart.midX, chart.midY - 4), font: fonts.tiny, theme.textDim, align: .center)
        }

        // Top spenders.
        _ = area.sliceTop(3)
        let list = HUD.panel(canvas, context, area, title: "top spenders")
        if b.spenders.isEmpty {
            canvas.text("NOTHING SPENT YET", at: Point(list.midX, list.midY - 6), font: fonts.small, theme.textDim, align: .center)
        }
        let rowH = 12
        for (i, s) in b.spenders.enumerated() {
            let y = list.y + i * rowH
            guard y + rowH - 2 <= list.maxY + 2 else { break }
            let tone = HUD.avatarTone(for: s.ref.id)
            let color = tone.color(theme)
            canvas.fill(Rect(list.x + 1, y + 3, 4, 6), s.running ? color : color.faded(0.4))
            canvas.text(s.title, at: Point(list.x + 9, y), font: fonts.small, theme.text, maxWidth: 128)
            let barX = list.x + 142, barW = list.w - 142 - 46
            canvas.fill(Rect(barX, y + 5, barW, 2), theme.edge.faded(0.7))
            canvas.fill(Rect(barX, y + 4, max(1, Int(Double(barW) * s.share)), 4), color)
            canvas.text(Format.cost(s.cost), at: Point(list.maxX - 1, y), font: fonts.small, color, align: .right)
        }
    }
}
