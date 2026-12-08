import Foundation
import GlanceCockpit
import GlanceCore

/// The panoramic clock: hours, minutes and seconds each fill a board in
/// 176 px numerals, readable from across the room, with the bezels as the
/// colons. One seconds rail runs the whole length of the wall, behind the
/// bezels too, so its light crosses from board to board where it
/// physically should. Further boards get the date and the agents.
public final class WallClockScreen: WallScreen {
    public let id = "wall-clock"
    public let title = "CLOCK"
    public let framesPerSecond = 5

    private let cockpit: CockpitStore?
    public var model: ClockModel
    private var geometry: WallGeometry?

    public init(cockpit: CockpitStore?, model: ClockModel = ClockModel()) {
        self.cockpit = cockpit
        self.model = model
    }

    public func arrange(_ geometry: WallGeometry) { self.geometry = geometry }

    enum Role: Equatable { case hours, minutes, seconds, date, agents, facts }

    static func roles(count: Int) -> [Role] {
        let digits: [Role] = [.hours, .minutes, .seconds]
        let extra: [Role] = [.agents, .date, .facts]
        if count <= 3 { return Array(digits.prefix(count)) }
        return digits + (0..<(count - 3)).map { extra[$0 % extra.count] }
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        guard let g = geometry else { return }
        let theme = context.theme
        let date = context.date
        let p = model.parts(date)
        let summary = cockpit.map { AgentSummary($0.state) }
        canvas.clear(theme.background)
        for band in WallKit.rowBands(g) { _ = HUD.frame(canvas, context, "backplate-idle", band, tone: .dim) }

        let order = g.boards.compactMap { g.screens[$0] }
        let roles = WallClockScreen.roles(count: order.count)
        for (r, role) in zip(order, roles) {
            switch role {
            case .hours: digits(canvas, context, r, String(format: "%02d", model.use24Hour ? p.hour : (p.hour + 11) % 12 + 1), label: "HOURS", color: theme.text)
            case .minutes: digits(canvas, context, r, String(format: "%02d", p.minute), label: "MINUTES", color: theme.text)
            case .seconds: digits(canvas, context, r, String(format: "%02d", p.second), label: "SECONDS", color: theme.accent)
            case .date: datePanel(canvas, context, r, p)
            case .agents: agentsPanel(canvas, context, r, summary)
            case .facts: factsPanel(canvas, context, r, date)
            }
        }
        colons(canvas, context, g, order: order, roles: roles, second: p.second)
        rail(canvas, context, g, p)
        footers(canvas, context, order: order, roles: roles, date: date, summary: summary)
    }

    // MARK: Numerals

    static let numeralTop = 30

    private func digits(_ canvas: Canvas, _ context: RenderContext, _ r: Rect, _ text: String, label: String, color: Color) {
        let theme = context.theme
        let big = context.assets.font("display-176")
        let ink = XKit.digitInk(big)
        canvas.text(label, at: Point(r.x + 22, r.y + 16), font: context.fonts.tiny, theme.textDim)
        XKit.digits(canvas, text, at: Point(r.midX, r.y + WallClockScreen.numeralTop + 8 - ink.top), font: big, color)
    }

    /// The bezels are the colons: two lit marks on each side of every gap
    /// between numerals, breathing with the seconds.
    private func colons(_ canvas: Canvas, _ context: RenderContext, _ g: WallGeometry, order: [Rect], roles: [Role], second: Int) {
        let theme = context.theme
        let on = second % 2 == 0
        let color = on ? theme.accent : theme.accent.faded(0.35)
        let digitRoles: [Role] = [.hours, .minutes, .seconds]
        for i in order.indices.dropLast() where digitRoles.contains(roles[i]) && i + 1 < roles.count && digitRoles.contains(roles[i + 1]) {
            let a = order[i], b = order[i + 1]
            guard a.y == b.y else { continue }
            let mid = a.y + WallClockScreen.numeralTop + 8 + 64
            for y in [mid - 26, mid + 18] {
                canvas.fillChamfered(Rect(a.maxX - 7, y, 5, 10), cut: 2, color)
                canvas.fillChamfered(Rect(b.x + 2, y, 5, 10), cut: 2, color)
            }
        }
    }

    // MARK: Seconds rail

    /// Sixty cells spread over the whole wall (bezels included), filled as
    /// the minute passes, with a bright head gliding between them.
    private func rail(_ canvas: Canvas, _ context: RenderContext, _ g: WallGeometry, _ p: ClockModel.Parts) {
        let theme = context.theme
        let bands = WallKit.rowBands(g)
        guard let band = bands.last else { return }
        let y = band.y + 190
        let left = band.x + 14, right = band.maxX - 14
        let pitch = Double(right - left) / 60
        let cellW = max(2, Int(pitch * 0.55))
        for i in 0..<60 {
            let x = left + Int(Double(i) * pitch)
            let major = i % 5 == 0
            let color: Color
            if i < p.second { color = major ? theme.accent : theme.accent.faded(0.6) }
            else { color = major ? theme.edge : theme.edge.faded(0.5) }
            canvas.fill(Rect(x, y + (major ? 0 : 3), cellW, major ? 10 : 7), color)
        }
        let head = left + Int((Double(p.second) + p.fraction) * pitch)
        canvas.fill(Rect(head - 1, y - 4, cellW + 2, 18), theme.text)
        canvas.fill(Rect(head - 12, y + 4, 10, 2), theme.text.faded(0.4))
    }

    // MARK: Footers and panels

    private func footers(_ canvas: Canvas, _ context: RenderContext, order: [Rect], roles: [Role], date: Date, summary: AgentSummary?) {
        let theme = context.theme, fonts = context.fonts
        let p = model.parts(date)
        for (r, role) in zip(order, roles) {
            let y = r.y + 210
            switch role {
            case .hours:
                canvas.text(model.dateLine(date), at: Point(r.x + 22, y), font: fonts.title, theme.accent)
                canvas.text("WK \(p.week)", at: Point(r.maxX - 22, y + 2), font: fonts.small, theme.textDim, align: .right)
            case .minutes:
                if let summary {
                    let tone = ClockScreen.tone(summary)
                    HUD.icon(canvas, context, summary.icon, at: Point(r.x + 20, y - 1), size: 16, tone: tone)
                    canvas.text(summary.text, at: Point(r.x + 40, y + 1), font: fonts.small, tone.color(theme), maxWidth: r.w - 60)
                } else {
                    canvas.text(model.zoneLabel(date), at: Point(r.midX, y), font: fonts.title, theme.accent, align: .center)
                }
            case .seconds:
                canvas.text(model.zoneLabel(date), at: Point(r.x + 22, y), font: fonts.title, theme.accent)
                canvas.text(String(Int(date.timeIntervalSince1970)), at: Point(r.maxX - 22, y), font: fonts.title, theme.accent2, align: .right)
            default:
                break
            }
        }
    }

    private func datePanel(_ canvas: Canvas, _ context: RenderContext, _ r: Rect, _ p: ClockModel.Parts) {
        let theme = context.theme, fonts = context.fonts
        canvas.text("DATE", at: Point(r.x + 22, r.y + 16), font: fonts.tiny, theme.textDim)
        canvas.text(ClockModel.weekdays[p.weekday - 1], at: Point(r.midX, r.y + 34), font: fonts.titleLarge, theme.accent, align: .center)
        XKit.digits(canvas, String(format: "%02d", p.day), at: Point(r.midX, r.y + 58), font: fonts.numeral, theme.text)
        canvas.text(ClockModel.months[p.month - 1] + " \(p.year)", at: Point(r.midX, r.y + 132), font: fonts.titleLarge, theme.accent2, align: .center)
    }

    private func agentsPanel(_ canvas: Canvas, _ context: RenderContext, _ r: Rect, _ summary: AgentSummary?) {
        let theme = context.theme, fonts = context.fonts
        canvas.text("AGENTS", at: Point(r.x + 22, r.y + 16), font: fonts.tiny, theme.textDim)
        guard let summary, let state = cockpit?.state else {
            canvas.text("NO AGENTS", at: Point(r.midX, r.y + 90), font: fonts.titleLarge, theme.textDim, align: .center)
            return
        }
        let cells: [(String, String, HUD.Tone)] = [
            ("NEED YOU", "\(summary.waiting)", summary.waiting > 0 ? .warn : .dim),
            ("RUNNING", "\(summary.running)", .ok),
            ("$ / HOUR", Format.cost(state.costPerHourNow), .accent2),
        ]
        for (i, cell) in cells.enumerated() {
            let x = r.x + 22 + i * 96
            canvas.text(cell.0, at: Point(x, r.y + 44), font: fonts.tiny, theme.textDim)
            canvas.text(cell.1, at: Point(x, r.y + 56), font: fonts.displayLarge, cell.2.color(theme))
        }
        HUD.toast(canvas, context, Rect(r.x + 14, r.y + 118, r.w - 28, 34), text: summary.text, icon: summary.icon, tone: ClockScreen.tone(summary))
    }

    private func factsPanel(_ canvas: Canvas, _ context: RenderContext, _ r: Rect, _ date: Date) {
        let theme = context.theme, fonts = context.fonts
        let day = model.calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let days = model.calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        canvas.text("TIME", at: Point(r.x + 22, r.y + 16), font: fonts.tiny, theme.textDim)
        HUD.stat(canvas, context, at: Point(r.x + 22, r.y + 44), label: "zone", value: model.zoneLabel(date), tone: .accent)
        HUD.stat(canvas, context, at: Point(r.x + 150, r.y + 44), label: "day", value: "\(day)/\(days)", tone: .accent)
        canvas.text("UNIX", at: Point(r.x + 22, r.y + 100), font: fonts.tiny, theme.textDim)
        canvas.text(String(Int(date.timeIntervalSince1970)), at: Point(r.x + 22, r.y + 110), font: fonts.displayLarge, theme.accent2)
    }
}
