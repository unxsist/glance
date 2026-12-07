import Foundation
import GlanceCockpit
import GlanceCore

/// The desk clock: what a board shows most of the day. Tap cycles the face;
/// the choice is remembered in `settings`.
public final class ClockScreen: Screen {
    public let id = "clock"
    public let title = "CLOCK"

    public private(set) var face: ClockFace
    public var model: ClockModel
    private let cockpit: CockpitStore?
    private let settings: PageSettings
    static let faceKey = "clock.face"

    public init(cockpit: CockpitStore?, settings: PageSettings, model: ClockModel = ClockModel(), face: ClockFace? = nil) {
        self.cockpit = cockpit
        self.settings = settings
        self.model = model
        self.face = face ?? settings.integer(ClockScreen.faceKey).flatMap(ClockFace.init(rawValue:)) ?? .digital
    }

    /// The orbital face sweeps smoothly; the others only change once a second.
    public var framesPerSecond: Int { face == .orbital ? 4 : 1 }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap = gesture else { return false }
        cycleFace()
        return true
    }

    /// Moves to the next face and remembers it.
    public func cycleFace() {
        face = face.next
        settings.set(face.rawValue, for: ClockScreen.faceKey)
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let summary = cockpit.map { AgentSummary($0.state) }
        switch face {
        case .digital: drawDigital(canvas, context, summary)
        case .orbital: drawOrbital(canvas, context, summary)
        case .binary: drawBinary(canvas, context, summary)
        case .night: drawNight(canvas, context, summary)
        }
    }

    static func tone(_ summary: AgentSummary?) -> HUD.Tone {
        switch summary?.mood {
        case .needsYou: return .warn
        case .running: return .ok
        case .idle: return .accent
        default: return .dim
        }
    }

    // MARK: Digital

    private func drawDigital(_ canvas: Canvas, _ context: RenderContext, _ summary: AgentSummary?) {
        let theme = context.theme
        let fonts = context.fonts
        let date = context.date
        let p = model.parts(date)
        canvas.clear(theme.background)
        HUD.backplate(canvas, context, idle: true, tone: .dim)

        // Date strip.
        canvas.text(model.dateLine(date), at: Point(22, 17), font: fonts.title, theme.accent)
        let week = "WK \(p.week)"
        if context.attention == 0 {
            canvas.text(week, at: Point(298, 19), font: fonts.small, theme.textDim, align: .right)
        }

        // Big time. The colon breathes with the seconds.
        let big = fonts.numeralHuge
        let ink = XKit.digitInk(big)
        let hm = model.hoursMinutes(date)
        let top = 40 - ink.top
        let width = XKit.digitsWidth(hm, font: big)
        let x0 = 160 - width / 2
        let parts = hm.split(separator: ":").map(String.init)
        let leftW = XKit.digitsWidth(parts[0], font: big)
        XKit.digits(canvas, parts[0], at: Point(x0, top), font: big, theme.text, align: .left)
        let colonW = big.width(of: ":")
        canvas.text(":", at: Point(x0 + leftW, top - 4), font: big, p.second % 2 == 0 ? theme.accent : theme.accent.faded(0.35))
        XKit.digits(canvas, parts[1], at: Point(x0 + leftW + colonW, top), font: big, theme.text, align: .left)
        if let m = model.meridiem(date) {
            canvas.text(m, at: Point(x0 + width + 2, 40), font: fonts.labelBold, theme.textDim)
        }

        // Seconds rail: sixty cells, five-second marks taller.
        let railY = 40 + ink.height + 14
        let cell = 3, gap = 1
        let railW = 60 * (cell + gap) - gap
        let rx = 160 - railW / 2
        for i in 0..<60 {
            let x = rx + i * (cell + gap)
            let major = i % 5 == 0
            let color: Color
            if i == p.second { color = theme.text }
            else if i < p.second { color = major ? theme.accent : theme.accent.faded(0.7) }
            else { color = major ? theme.edge : theme.edge.faded(0.55) }
            canvas.fill(Rect(x, railY + (major ? 0 : 2), cell, major ? 8 : 6), color)
        }
        canvas.text(model.seconds(date), at: Point(rx + railW + 6, railY - 1), font: fonts.small, theme.textDim)
        canvas.text("SEC", at: Point(rx - 6, railY), font: fonts.tiny, theme.textDim, align: .right)

        // A strip of small facts: zone, day of year, Unix time.
        let stripY = railY + 18
        let dayOfYear = model.calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let daysInYear = model.calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        HUD.stat(canvas, context, at: Point(24, stripY), label: "zone", value: model.zoneLabel(date), tone: .accent)
        HUD.stat(canvas, context, at: Point(108, stripY), label: "day", value: "\(dayOfYear)/\(daysInYear)", tone: .accent)
        canvas.text("UNIX", at: Point(296, stripY), font: fonts.tiny, theme.textDim, align: .right)
        canvas.text(String(Int(date.timeIntervalSince1970)), at: Point(296, stripY + 9), font: fonts.heading, theme.accent2, align: .right)

        // Agent summary.
        let toastRect = Rect(14, 188, 292, 34)
        if let summary {
            HUD.toast(canvas, context, toastRect, text: summary.text, icon: summary.icon, tone: ClockScreen.tone(summary))
        } else {
            HUD.toast(canvas, context, toastRect, text: "GLANCE", icon: "clock", tone: .dim)
        }
    }

    // MARK: Orbital

    private func drawOrbital(_ canvas: Canvas, _ context: RenderContext, _ summary: AgentSummary?) {
        let theme = context.theme
        let fonts = context.fonts
        let date = context.date
        let p = model.parts(date)
        canvas.clear(theme.background)
        HUD.backplate(canvas, context, idle: true, tone: .dim)

        let c = Point(160, 120)
        let sec = (Double(p.second) + p.fraction) / 60
        let min = (Double(p.minute) + sec) / 60
        let hour = (Double(p.hour % 12) + min) / 12

        // Bezel ticks: minutes, with the hours longer and lit.
        XKit.ticks(canvas, center: c, radius: 113, count: 60, length: 2, major: 5, majorLength: 6, theme.edge, majorColor: theme.textDim)

        // Orbits, outside in: seconds, minutes, hours.
        let orbits: [(r: Double, t: Double, v: Double, color: Color)] = [
            (103, 3, sec, theme.text),
            (92, 7, min, theme.accent),
            (78, 9, hour, theme.accent2),
        ]
        for o in orbits {
            canvas.ring(center: c, radius: o.r, thickness: o.t, startDegrees: 0, endDegrees: 360, theme.edge.faded(0.45))
            if o.v > 0.001 {
                canvas.ring(center: c, radius: o.r, thickness: o.t, startDegrees: 0, endDegrees: o.v * 360, o.color.faded(o.r > 100 ? 0.55 : 0.9))
            }
            // A bright satellite riding the tip of each orbit.
            let tip = XKit.polar(c, o.r, degrees: o.v * 360)
            canvas.fillCircle(center: tip, radius: o.t / 2 + 2.5, o.color.mixed(with: .white, 0.35))
        }

        // Centre: time, seconds, date.
        let mid = fonts.displayLarge
        let ink = XKit.digitInk(mid)
        let hm = model.hoursMinutes(date)
        XKit.digits(canvas, hm, at: Point(c.x, c.y - 14 - ink.top - ink.height / 2), font: mid, theme.text)
        canvas.text(model.shortDate(date), at: Point(c.x, c.y + 14), font: fonts.small, theme.accent, align: .center)
        XKit.digits(canvas, model.seconds(date), at: Point(c.x, c.y + 30), font: fonts.title, theme.textDim)

        // Corners: day of month, week, zone, agents.
        canvas.text(model.weekday(date), at: Point(14, 14), font: fonts.tiny, theme.textDim)
        canvas.text(String(format: "%02d", p.day), at: Point(13, 23), font: fonts.titleLarge, theme.accent)
        canvas.text(model.month(date), at: Point(14, 45), font: fonts.tiny, theme.textDim)
        if let m = model.meridiem(date), context.attention == 0 {
            canvas.text(m, at: Point(306, 14), font: fonts.labelBold, theme.textDim, align: .right)
        }
        canvas.text("WK", at: Point(14, 196), font: fonts.tiny, theme.textDim)
        canvas.text("\(p.week)", at: Point(13, 205), font: fonts.titleLarge, theme.accent)
        if let summary {
            let tone = ClockScreen.tone(summary)
            let count = summary.mood == .needsYou ? summary.waiting : summary.running
            HUD.icon(canvas, context, summary.icon, at: Point(284, 190), size: 24, tone: tone)
            canvas.text("\(count)", at: Point(278, 196), font: fonts.titleLarge, tone.color(theme), align: .right)
        }
    }

    // MARK: Binary

    private func drawBinary(_ canvas: Canvas, _ context: RenderContext, _ summary: AgentSummary?) {
        let theme = context.theme
        let fonts = context.fonts
        let date = context.date
        canvas.clear(theme.background)
        HUD.backplate(canvas, context, idle: true, tone: .dim)
        canvas.text("BCD", at: Point(22, 17), font: fonts.title, theme.accent)
        canvas.text(model.shortDate(date), at: Point(70, 19), font: fonts.small, theme.textDim)

        let digits = model.bcd(date)
        let cell = 26, gap = 6, pairGap = 16
        let columnsW = 6 * cell + 5 * gap + 2 * pairGap
        var x = 160 - columnsW / 2 + 10
        let bottom = 176
        let weightsX = x - 22
        for bit in 0..<4 {
            canvas.text("\(1 << bit)", at: Point(weightsX, bottom - (bit + 1) * (cell + gap) + cell / 2 - 4), font: fonts.tiny, theme.textDim)
        }
        let tones: [Color] = [theme.accent2, theme.accent2, theme.accent, theme.accent, theme.ok, theme.ok]
        for (i, value) in digits.enumerated() {
            for bit in 0..<ClockModel.bcdBits[i] {
                let r = Rect(x, bottom - (bit + 1) * (cell + gap), cell, cell)
                if value >> bit & 1 == 1 {
                    canvas.fillChamfered(r, cut: 5, tones[i], corners: [.topLeft, .bottomRight])
                    canvas.fillChamfered(r.inset(5), cut: 3, tones[i].mixed(with: .white, 0.45), corners: [.topLeft, .bottomRight])
                } else {
                    canvas.strokeChamfered(r, cut: 5, theme.edge, corners: [.topLeft, .bottomRight])
                }
            }
            canvas.text("\(value)", at: Point(x + cell / 2, bottom + 4), font: fonts.titleLarge, tones[i], align: .center)
            x += cell + gap + (i % 2 == 1 ? pairGap : 0)
        }
        let labels = ["HRS", "MIN", "SEC"]
        x = 160 - columnsW / 2 + 10
        for label in labels {
            canvas.text(label, at: Point(x + cell + gap / 2, bottom + 26), font: fonts.tiny, theme.textDim, align: .center)
            x += 2 * (cell + gap) + pairGap
        }
        if let summary, summary.mood == .needsYou {
            HUD.icon(canvas, context, "needs-you", at: Point(286, 206), size: 16, tone: .warn)
        }
    }

    // MARK: Night

    private func drawNight(_ canvas: Canvas, _ context: RenderContext, _ summary: AgentSummary?) {
        let theme = context.theme
        let fonts = context.fonts
        let date = context.date
        let p = model.parts(date)
        canvas.clear(theme.background.faded(0.6))

        // Drift slowly so no pixel stays lit all night; moves once a minute.
        let step = p.hour * 60 + p.minute
        let dx = Int((18 * sin(Double(step) * 0.37)).rounded())
        let dy = Int((14 * sin(Double(step) * 0.23 + 1)).rounded())
        let big = fonts.numeral
        let ink = XKit.digitInk(big)
        let center = Point(160 + dx, 108 + dy)
        let dimText = theme.textDim.mixed(with: theme.background, 0.35)
        XKit.digits(canvas, model.hoursMinutes(date), at: Point(center.x, center.y - ink.top - ink.height / 2), font: big, dimText)
        canvas.text(model.shortDate(date), at: Point(center.x, center.y + ink.height / 2 + 10), font: fonts.tiny, theme.textDim.faded(0.55), align: .center)
        if let summary, summary.mood == .needsYou {
            canvas.fillCircle(center: Point(center.x, center.y + ink.height / 2 + 28), radius: 2.5, theme.warn.faded(0.6))
        }
    }
}
