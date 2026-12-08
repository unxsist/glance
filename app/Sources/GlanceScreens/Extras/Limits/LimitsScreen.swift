import Foundation
import GlanceCockpit
import GlanceCore

/// What the limits page shows, computed from one cockpit state: a row per
/// agent that reports its plan's limits, a gauge per window.
public struct LimitsSummary: Equatable {
    public struct Gauge: Equatable {
        /// `5 HOURS`, `WEEK`.
        public var label: String
        /// Percent used now, 0...100 (0 once the window has reset).
        public var used: Double
        /// The share of the window that has passed, 0...1: where steady use
        /// would stand. Nil when the window gives no reset time or length.
        public var pace: Double?
        /// `2h 14m` until the reset; `RESET` once it has passed; nil when unknown.
        public var countdown: String?
        /// The clock time of the reset: `16:40`, or `THU 09:00` on another day.
        public var resetTime: String?
        /// The numbers are from a window that is over.
        public var isReset: Bool

        /// 75% and up is a warning, 90% and up is danger.
        public var tone: HUD.Tone {
            if isReset { return .dim }
            return used >= 90 ? .danger : (used >= 75 ? .warn : .accent)
        }

        /// Use runs ahead of the window: at this rate the limit comes first.
        public var aheadOfPace: Bool {
            guard let pace, !isReset else { return false }
            return used / 100 > pace
        }

        /// The number in the ring: percent used, or left.
        public func shown(left: Bool) -> Int {
            let value = Int(min(100, used).rounded())
            return left ? 100 - value : value
        }
    }

    public struct Row: Equatable {
        public var kind: AgentKind
        /// `CLAUDE`, `CODEX`.
        public var name: String
        /// `AS OF 14:02` when the numbers are more than ten minutes old.
        public var asOf: String?
        public var gauges: [Gauge]
    }

    public var rows: [Row]
    /// The oldest `asOf` among the rows, for the header.
    public var asOf: String?

    public init(_ state: CockpitState, now: Date, timeZone: TimeZone = .current) {
        var rows: [Row] = []
        var oldest: (Date, String)?
        for kind in state.limitKinds {
            guard let limits = state.limits[kind] else { continue }
            var asOf: String?
            if limits.isStale(at: now) {
                let text = "AS OF " + LimitsSummary.clock(limits.receivedAt, now: now, timeZone: timeZone)
                asOf = text
                if oldest == nil || limits.receivedAt < oldest!.0 { oldest = (limits.receivedAt, text) }
            }
            let gauges = limits.windows.map { w -> Gauge in
                let reset = w.isReset(at: now)
                return Gauge(
                    label: w.label, used: w.used(at: now), pace: w.pace(at: now),
                    countdown: reset ? "RESET" : w.remaining(at: now).map(LimitsSummary.countdown),
                    resetTime: w.resetsAt.map { LimitsSummary.clock(Date(timeIntervalSince1970: $0), now: now, timeZone: timeZone) },
                    isReset: reset)
            }
            rows.append(Row(kind: kind, name: kind.tag, asOf: asOf, gauges: gauges))
        }
        self.rows = rows
        asOf = oldest?.1
    }

    /// `2h 14m`, `6d 23h`, `7m`; under a minute `<1m`, so the page changes
    /// once a minute and not every second.
    static func countdown(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "<1m" : XFormat.duration(seconds)
    }

    /// `16:40` for a time on `now`'s day, `THU 09:00` within a week of it,
    /// `7 DEC` beyond.
    static func clock(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.hour, .minute, .weekday, .day, .month], from: date)
        let time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if abs(date.timeIntervalSince(now)) < 7 * 86_400 {
            let days = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
            return days[((c.weekday ?? 1) - 1) % 7] + " " + time
        }
        let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
        return "\(c.day ?? 1) " + months[((c.month ?? 1) - 1) % 12]
    }
}

/// The subscription limits of the agents that report them: for each window
/// a ring with the percent used, the time until it resets and when that is.
///
/// A tick on each ring marks how much of the window has passed; fill beyond
/// the tick means the plan is being used faster than the window runs. Tap
/// switches between percent used and percent left.
public final class LimitsScreen: Screen {
    public let id = "limits"
    public let title = "LIMITS"
    // The countdowns change once a minute; a frame that did not change
    // costs nothing on the link.
    public let framesPerSecond = 1
    private let cockpit: CockpitStore
    private let settings: PageSettings
    private let timeZone: TimeZone
    static let leftKey = "limits.left"

    public init(cockpit: CockpitStore, settings: PageSettings, timeZone: TimeZone = .current) {
        self.cockpit = cockpit
        self.settings = settings
        self.timeZone = timeZone
    }

    /// Whether the rings show percent left instead of percent used.
    public var showsLeft: Bool { settings.integer(LimitsScreen.leftKey) == 1 }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap = gesture, !cockpit.state.limitKinds.isEmpty else { return false }
        settings.set(showsLeft ? 0 : 1, for: LimitsScreen.leftKey)
        return true
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let summary = LimitsSummary(cockpit.state, now: context.date, timeZone: timeZone)
        HUD.background(canvas, context)
        let body = HUD.header(canvas, context, title: "Limits", trailing: summary.asOf)
        // The timer icon after the title.
        let titleX = HUD.slice(context, "header").content(of: Rect(0, 0, canvas.width, 22)).x
        HUD.icon(canvas, context, "timer", at: Point(titleX + context.fonts.title.width(of: "LIMITS") + 7, 3), size: 16, tone: .accent)
        var area = body.inset(dx: 5, dy: 4)
        _ = area.sliceBottom(4)  // page dots

        switch summary.rows.count {
        case 0:
            drawEmpty(canvas, context, area)
        case 1:
            drawSingle(canvas, context, area, summary.rows[0])
        default:
            // Two rows fill the page: Claude Code and Codex are the agents
            // with an official source for these numbers.
            let rows = Array(summary.rows.prefix(2))
            let height = (area.h - 3) / 2
            for (i, row) in rows.enumerated() {
                drawRow(canvas, context, area.sliceTop(height), row)
                if i == 0 { _ = area.sliceTop(3) }
            }
        }
    }

    // MARK: Layouts

    /// One agent: two large rings side by side.
    private func drawSingle(_ canvas: Canvas, _ context: RenderContext, _ area: Rect, _ row: LimitsSummary.Row) {
        let theme = context.theme
        let fonts = context.fonts
        let warn = row.gauges.map(\.tone).contains(.danger) ? HUD.Tone.danger : (row.gauges.map(\.tone).contains(.warn) ? .warn : .accent)
        var content = HUD.panel(canvas, context, area, tone: warn, highlighted: warn != .accent)
        var head = content.sliceTop(20)
        HUD.icon(canvas, context, "agent", at: Point(head.x, head.y + 1), size: 16, tone: .accent)
        _ = head.sliceLeft(21)
        canvas.text(row.kind.displayName.uppercased(), at: Point(head.x, head.y + 2), font: fonts.labelBold, theme.text)
        if let asOf = row.asOf {
            canvas.text(asOf, at: Point(head.maxX, head.y + 5), font: fonts.small, theme.warn, align: .right)
        } else {
            canvas.text(showsLeft ? "PERCENT LEFT" : "PERCENT USED", at: Point(head.maxX, head.y + 6), font: fonts.tiny, theme.textDim, align: .right)
        }

        let gauges = Array(row.gauges.prefix(2))
        let cellW = content.w / max(1, gauges.count)
        for (i, g) in gauges.enumerated() {
            let cell = Rect(content.x + i * cellW, content.y, cellW, content.h)
            let color = g.tone.color(theme)
            canvas.text(g.label, at: Point(cell.midX, cell.y), font: fonts.labelBold, g.isReset ? theme.textDim : theme.text, align: .center)
            let center = Point(cell.midX, cell.y + 68)
            ring(canvas, context, g, center: center, radius: 42, thickness: 8)
            let number = "\(g.shown(left: showsLeft))"
            let font = fonts.display
            let ink = XKit.digitInk(font)
            XKit.digits(canvas, number, at: Point(center.x, center.y - ink.top - ink.height / 2 - 5), font: font, g.isReset ? theme.textDim : theme.text)
            canvas.text(showsLeft ? "% LEFT" : "% USED", at: Point(center.x, center.y + 12), font: fonts.tiny, theme.textDim, align: .center)

            let y = center.y + 52
            if let countdown = g.countdown {
                canvas.text(countdown.uppercased(), at: Point(cell.midX, y), font: fonts.heading, g.isReset ? theme.textDim : color, align: .center)
            }
            if let time = g.resetTime {
                canvas.text((g.isReset ? "SINCE " : "RESETS ") + time, at: Point(cell.midX, y + 21), font: fonts.small, theme.textDim, align: .center)
            } else if g.countdown == nil {
                canvas.text("NO RESET TIME", at: Point(cell.midX, y + 6), font: fonts.small, theme.textDim, align: .center)
            }
        }
    }

    /// One of two agents: the name on the left, a ring per window with its
    /// times beside it.
    private func drawRow(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, _ row: LimitsSummary.Row) {
        let theme = context.theme
        let fonts = context.fonts
        let worst = row.gauges.map(\.tone).contains(.danger) ? HUD.Tone.danger : (row.gauges.map(\.tone).contains(.warn) ? .warn : .accent)
        var content = HUD.panel(canvas, context, rect, tone: worst, highlighted: worst != .accent)
        let leader = content.sliceLeft(40)
        HUD.icon(canvas, context, "agent", center: Point(leader.midX - 1, leader.y + 16), size: 24, tone: row.asOf == nil ? .accent : .dim)
        canvas.text(row.name, at: Point(leader.midX - 1, leader.y + 32), font: fonts.tiny, theme.text, align: .center)
        if let asOf = row.asOf {
            // "AS OF" over the time: the column is narrow.
            canvas.text("AS OF", at: Point(leader.midX - 1, leader.y + 46), font: fonts.tiny, theme.warn, align: .center)
            canvas.text(String(asOf.dropFirst(6)), at: Point(leader.midX - 1, leader.y + 56), font: fonts.tiny, theme.warn, align: .center)
        } else {
            canvas.text(showsLeft ? "LEFT" : "USED", at: Point(leader.midX - 1, leader.y + 46), font: fonts.tiny, theme.textDim, align: .center)
        }

        let gauges = Array(row.gauges.prefix(2))
        let cellW = content.w / 2
        for (i, g) in gauges.enumerated() {
            let cell = Rect(content.x + i * cellW, content.y, cellW, content.h)
            let color = g.tone.color(theme)
            let center = Point(cell.x + 33, cell.midY)
            ring(canvas, context, g, center: center, radius: 26, thickness: 6)
            let number = "\(g.shown(left: showsLeft))"
            let font = fonts.heading
            let ink = XKit.digitInk(font)
            XKit.digits(canvas, number, at: Point(center.x, center.y - ink.top - ink.height / 2 - 3), font: font, g.isReset ? theme.textDim : theme.text)
            canvas.text("%", at: Point(center.x, center.y + 8), font: fonts.tiny, theme.textDim, align: .center)

            let x = cell.x + 70
            let width = cell.maxX - x
            canvas.text(g.label, at: Point(x, cell.midY - 25), font: fonts.tiny, g.isReset ? theme.textDim : theme.text, maxWidth: width)
            if let countdown = g.countdown {
                canvas.text(countdown.uppercased(), at: Point(x, cell.midY - 14), font: fonts.labelBold, g.isReset ? theme.textDim : color, maxWidth: width)
            } else {
                canvas.text("NO RESET", at: Point(x, cell.midY - 10), font: fonts.tiny, theme.textDim, maxWidth: width)
            }
            if let time = g.resetTime {
                canvas.text(time, at: Point(x, cell.midY + 5), font: fonts.small, theme.textDim, maxWidth: width)
            }
        }
    }

    /// Nothing reported yet: say how to turn it on.
    private func drawEmpty(_ canvas: Canvas, _ context: RenderContext, _ area: Rect) {
        let theme = context.theme
        let fonts = context.fonts
        var content = HUD.panel(canvas, context, area, title: "plan limits")
        HUD.icon(canvas, context, "timer", center: Point(content.midX, content.y + 20), size: 24, tone: .dim)
        _ = content.sliceTop(38)
        canvas.text("NO LIMITS REPORTED YET", at: Point(content.midX, content.y), font: fonts.labelBold, theme.text, align: .center)
        _ = content.sliceTop(26)
        let blocks: [(String, [String])] = [
            ("CLAUDE CODE", ["run once: glancectl statusline install", "then send a message in a session"]),
            ("CODEX", ["sign in with your plan: Glance asks Codex"]),
        ]
        for (label, lines) in blocks {
            canvas.text(label, at: Point(content.midX, content.y), font: fonts.tiny, theme.accent, align: .center)
            _ = content.sliceTop(11)
            for line in lines {
                canvas.text(line, at: Point(content.midX, content.y), font: fonts.small, theme.text, align: .center, maxWidth: content.w - 4)
                _ = content.sliceTop(13)
            }
            _ = content.sliceTop(7)
        }
        canvas.text("PLANS ONLY: AN API KEY HAS NO SUCH LIMITS", at: Point(content.midX, content.maxY - 12), font: fonts.tiny, theme.textDim, align: .center)
    }

    // MARK: The ring

    /// The painted gauge with the window's use on it and the pace tick. The
    /// ring always agrees with the number inside it: with percent left it
    /// drains instead of fills, and the tick marks the time still to come.
    private func ring(_ canvas: Canvas, _ context: RenderContext, _ g: LimitsSummary.Gauge, center: Point, radius: Double, thickness: Double) {
        let theme = context.theme
        let left = showsLeft
        HUD.gauge(canvas, context, center: center, radius: radius, value: (left ? 100 - min(100, g.used) : g.used) / 100, tone: g.tone, thickness: thickness)
        // Where steady use would be: a tick across the ring. `HUD.gauge`
        // sweeps 270 degrees from the lower left.
        guard let pace = g.pace else { return }
        let degrees = 225 + 270 * (left ? 1 - pace : pace)
        let inner = XKit.polar(center, radius - thickness / 2 - 2, degrees: degrees)
        let outer = XKit.polar(center, radius + thickness / 2 + 2, degrees: degrees)
        canvas.line(from: inner, to: outer, theme.background, width: 4)
        canvas.line(from: inner, to: outer, theme.text, width: 2)
    }
}
