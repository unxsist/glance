import Foundation
import GlanceCore

/// Overhead: the aircraft in the sky around you, right now.
///
/// A scope with you in the middle and north up; every aircraft in range is
/// a small painted aircraft pointing the way it flies, with the trail of
/// where it was. The nearest one, or the one you tapped, is read out
/// beside the scope: who it is, where it comes from and goes to when that
/// is known, how high, how fast, which way, and where to look for it.
///
/// Tap an aircraft to read it, tap elsewhere for the next one out. Hold to
/// change the range. See docs/overhead.md for where the data comes from
/// and what is sent to get it.
public final class OverheadScreen: Screen {
    public let id = "overhead"
    public let title = "OVERHEAD"
    /// The sweep turns in steps; everything else changes once a second or
    /// slower, so four frames a second is all the page asks for.
    public let framesPerSecond = 4

    private let source: OverheadSource
    public private(set) var selection = OverheadSelection()
    /// Radius of the scope in nautical miles.
    public private(set) var range: Int
    /// What the last frame drew, for hit-testing taps.
    private var drawn: [Aircraft] = []
    private var canSelect = false
    /// The configured range last seen, to follow a change of the setting.
    private var configuredRange: Int

    static let center = Point(103, 124)
    static let radius = 88.0
    static let sweepPeriod = 8.0
    /// The scope shows the nearest aircraft up to this many; the header
    /// still counts all of them.
    static let maximumContacts = 40

    public init(source: OverheadSource, range: Int? = nil) {
        self.source = source
        self.range = range ?? source.defaultRange
        configuredRange = source.defaultRange
    }

    /// Gallery and tests: read out this aircraft, as if it had been tapped.
    public func select(_ hex: String) { selection.pick(hex) }

    // MARK: Touch

    static func position(_ a: Aircraft, range: Int) -> Point {
        let k = radius / Double(range)
        return Point(center.x + Int((a.east * k).rounded()), center.y - Int((a.north * k).rounded()))
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        switch gesture {
        case .tap(let p):
            guard canSelect, !drawn.isEmpty else { return false }
            // The aircraft under the finger, else the next one outwards.
            let near = drawn.map { a -> (Aircraft, Int) in
                let q = OverheadScreen.position(a, range: range)
                return (a, (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y))
            }.min { $0.1 < $1.1 }
            if let near, near.1 <= 20 * 20 {
                selection.pick(near.0.hex)
            } else {
                selection.next(in: drawn)
            }
            return true
        case .longPress:
            guard canSelect else { return false }
            let ranges = OverheadSettings.ranges
            let i = ranges.firstIndex(of: range) ?? -1
            range = ranges[(i + 1) % ranges.count]
            return true
        case .swipe:
            return false
        }
    }

    // MARK: Drawing

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        if source.defaultRange != configuredRange {
            configuredRange = source.defaultRange
            range = configuredRange
        }
        let snapshot = source.snapshot(at: context.date, rangeNm: range)
        HUD.background(canvas, context)

        if snapshot.state == .setup {
            canSelect = false
            drawn = []
            HUD.header(canvas, context, title: "Overhead")
            drawSetup(canvas, context)
            return
        }
        canSelect = true
        let units = snapshot.units
        let all = snapshot.aircraft
        let shown = Array(all.prefix(OverheadScreen.maximumContacts))
        drawn = shown
        let selected = selection.current(in: shown)

        let count = all.count == 1 ? "1 AIRCRAFT" : "\(all.count) AIRCRAFT"
        HUD.header(canvas, context, title: "Overhead", trailing: snapshot.state == .lost || snapshot.state == .waiting ? nil : "\(count) · \(units.range(Double(range)))")

        drawScope(canvas, context, snapshot, shown: shown, selected: selected)

        let side = Rect(200, 26, 116, 192)
        if let selected {
            drawReadout(canvas, context, side, selected, snapshot)
        } else {
            drawQuiet(canvas, context, side, snapshot)
        }
        drawCredit(canvas, context, snapshot)
    }

    // MARK: Scope

    private func drawScope(_ canvas: Canvas, _ context: RenderContext, _ snapshot: OverheadSnapshot, shown: [Aircraft], selected: Aircraft?) {
        let theme = context.theme, fonts = context.fonts
        let c = OverheadScreen.center, r = OverheadScreen.radius
        let dead = snapshot.state == .lost
        canvas.fillCircle(center: c, radius: r, theme.panel)
        for third in 1...3 {
            let rr = r * Double(third) / 3
            canvas.ring(center: c, radius: rr, thickness: 1, startDegrees: 0, endDegrees: 360, theme.edge)
            let label = snapshot.units.range(Double(range) * Double(third) / 3)
            canvas.text(label, at: Point(c.x + 3, c.y + Int(rr) - 9), font: fonts.tiny, theme.textDim)
        }
        canvas.fill(Rect(c.x - Int(r), c.y, 2 * Int(r), 1), theme.edge.faded(0.6))
        canvas.fill(Rect(c.x, c.y - Int(r), 1, 2 * Int(r)), theme.edge.faded(0.6))
        XKit.ticks(canvas, center: c, radius: r + 4, count: 36, length: 2, major: 9, majorLength: 5, theme.edge, majorColor: theme.textDim)
        // North is up. The letter sits on the rim, on a patch of panel so
        // the ring does not run through it.
        canvas.fill(Rect(c.x - 5, c.y - Int(r) - 2, 11, 9), theme.panel)
        canvas.text("N", at: Point(c.x + 1, c.y - Int(r) - 2), font: fonts.tiny, theme.accent, align: .center)

        // The sweep turns while the page listens; a scope without data stands still.
        let sweep = (context.time / OverheadScreen.sweepPeriod).truncatingRemainder(dividingBy: 1) * 360
        if !dead {
            for (k, fade) in [(2, 0.2), (1, 0.4), (0, 0.85)] {
                let a = sweep - Double(k) * 5
                canvas.line(from: c, to: XKit.polar(c, r - 1, degrees: a), theme.accent.faded(fade), width: k == 0 ? 1.4 : 1)
            }
        }

        // You are here.
        canvas.ring(center: c, radius: 4, thickness: 1, startDegrees: 0, endDegrees: 360, theme.accent.faded(dead ? 0.4 : 0.9))
        canvas.fillCircle(center: c, radius: 1.5, dead ? theme.textDim : theme.text)

        if let selected {
            // A line out to the selected aircraft: the way to look.
            let p = OverheadScreen.position(selected, range: range)
            let tone = selected.emergency != nil ? theme.danger : theme.accent
            canvas.line(from: XKit.polar(c, 6, degrees: selected.bearing), to: p, tone.faded(0.45), width: 1)
        }

        // Farthest first, so the nearest are drawn on top.
        canvas.withClip(Rect(c.x - Int(r) - 8, c.y - Int(r) - 8, 2 * Int(r) + 17, 2 * Int(r) + 17)) {
            for aircraft in shown.reversed() {
                let p = OverheadScreen.position(aircraft, range: range)
                let urgent = aircraft.emergency != nil
                let base = urgent ? theme.danger : (snapshot.state == .stale ? theme.textDim : theme.accent)
                // Low is bright, high is dim: what is close to you stands out.
                let level: Double
                switch aircraft.feet ?? 0 {
                case ..<10_000: level = 1
                case ..<25_000: level = 0.8
                default: level = 0.62
                }
                var since = (sweep - aircraft.bearing).truncatingRemainder(dividingBy: 360)
                if since < 0 { since += 360 }
                let lit = !dead && snapshot.state != .stale && since < 34
                let isSelected = aircraft.hex == selected?.hex
                // The trail: where it was in the last reports, oldest faintest.
                let trail = snapshot.trails[aircraft.hex] ?? []
                for (i, t) in trail.enumerated() {
                    let q = Point(c.x + Int((t.east * r / Double(range)).rounded()), c.y - Int((t.north * r / Double(range)).rounded()))
                    canvas.fill(Rect(q.x, q.y, 2, 2), base.faded(0.3 + 0.2 * Double(i + 3 - trail.count)))
                }
                var color = isSelected && !urgent && snapshot.state != .stale ? theme.text : base.faded(level)
                if lit { color = color.mixed(with: .white, 0.35) }
                let size = aircraft.shape == .light ? 11 : (aircraft.isOnGround ? 9 : 13)
                OverheadSprites.draw(canvas, context, shape: aircraft.shape, center: p, size: isSelected ? size + 2 : size, heading: aircraft.track ?? 0, color)
                if urgent {
                    let on = Int(context.time * 2) % 2 == 0
                    canvas.ring(center: p, radius: 11, thickness: 1.5, startDegrees: 0, endDegrees: 360, on ? theme.danger : theme.danger.faded(0.35))
                }
                if isSelected {
                    XKit.brackets(canvas, Rect(p.x - 11, p.y - 11, 23, 23), urgent ? theme.danger : theme.text, length: 5)
                }
            }
        }
    }

    // MARK: Readout

    private func drawReadout(_ canvas: Canvas, _ context: RenderContext, _ side: Rect, _ a: Aircraft, _ snapshot: OverheadSnapshot) {
        let theme = context.theme, fonts = context.fonts
        let units = snapshot.units
        let urgent = a.emergency != nil
        let tone: HUD.Tone = urgent ? .danger : (snapshot.state == .stale ? .dim : .accent)
        let title = urgent ? "squawk \(a.squawk ?? "")" : (selection.picked == nil ? "nearest" : "selected")
        let card = HUD.panel(canvas, context, side, title: title, tone: tone, highlighted: urgent)
        let ink = urgent ? theme.danger : theme.text
        var y = card.y + 2

        // Who.
        let name = a.name
        let nameFont = fonts.titleLarge.width(of: name) <= card.w ? fonts.titleLarge : fonts.title
        canvas.text(name, at: Point(card.x, y), font: nameFont, ink, maxWidth: card.w)
        y += fonts.titleLarge.lineHeight + 1
        if let emergency = a.emergency {
            // What the code means takes the place of the type.
            HUD.badge(canvas, context, at: Point(card.x, y), text: emergency, tone: .danger)
            y += 15
        } else {
            if let type = a.type {
                canvas.text(type.uppercased(), at: Point(card.x, y), font: fonts.tiny, theme.text, maxWidth: card.w)
            }
            if let model = a.model {
                canvas.text(model.uppercased(), at: Point(card.x, y + 9), font: fonts.tiny, theme.textDim, maxWidth: card.w)
            }
            y += 18
        }
        y += 4

        // From and to, when the route database knows the flight.
        let routeTop = y
        if case .known(let route) = source.route(for: a, at: context.date) {
            let font = fonts.labelBold
            canvas.text(route.origin.code, at: Point(card.x, y), font: font, ink)
            canvas.text(route.destination.code, at: Point(card.maxX, y), font: font, ink, align: .right)
            // The flight between them: a line and the aircraft, flying right.
            let from = card.x + font.width(of: route.origin.code) + 4
            let to = card.maxX - font.width(of: route.destination.code) - 4
            if to - from >= 18 {
                XKit.dashes(canvas, y: y + font.lineHeight / 2, from: from, to: to, theme.edge, on: 2, off: 2)
                let mid = Point((from + to) / 2, y + font.lineHeight / 2)
                canvas.fill(Rect(mid.x - 7, mid.y - 6, 15, 13), theme.panel)
                OverheadSprites.draw(canvas, context, shape: a.shape, center: mid, size: 11, heading: 90, urgent ? theme.danger : theme.accent)
            }
            y += font.lineHeight
            let half = card.w / 2 - 2
            if let city = route.origin.city {
                canvas.text(city.uppercased(), at: Point(card.x, y), font: fonts.tiny, theme.textDim, maxWidth: half)
            }
            if let city = route.destination.city {
                canvas.text(fonts.tiny.truncated(city.uppercased(), toWidth: half), at: Point(card.maxX, y), font: fonts.tiny, theme.textDim, align: .right)
            }
            y += 10
        } else if let owner = a.operatorName, !urgent {
            let lines = canvas.paragraph(owner.uppercased(), in: Rect(card.x, y, card.w, 18), font: fonts.tiny, theme.textDim, maxLines: 2)
            y += lines * 9 + 1
        }
        // The numbers keep their place whether or not there is a route.
        y = max(y + 3, routeTop + 29)

        // How high, how fast, which way.
        func row(_ label: String, _ value: String, _ unit: String, mark: Int = 0) {
            canvas.text(label, at: Point(card.x, y + 5), font: fonts.tiny, theme.textDim)
            let font = fonts.labelBold
            var x = card.x + 23
            x += canvas.text(value, at: Point(x, y), font: font, ink)
            if !unit.isEmpty { x += canvas.text(unit, at: Point(x + 3, y + 5), font: fonts.tiny, theme.textDim) + 3 }
            if mark != 0 {
                // Climbing or descending.
                let m = Point(min(card.maxX - 5, x + 7), y + 8)
                let d = mark > 0 ? -1 : 1
                canvas.fillPolygon([Point(m.x, m.y + 4 * d), Point(m.x - 4, m.y - 3 * d), Point(m.x + 4, m.y - 3 * d)], urgent ? theme.danger : theme.accent)
            }
            y += 17
        }
        if let (value, unit) = units.altitude(a.altitude) { row("ALT", value, unit, mark: a.trend) }
        if let (value, unit) = units.speed(a.speed) { row("SPD", value, unit) }
        if let track = a.track {
            row("HDG", String(format: "%03d°", Int(track.rounded()) % 360), OverheadUnits.compass(track))
        }

        // Where to look: how far, which way, how high above the horizon.
        let bottom = card.maxY - 34
        canvas.fill(Rect(card.x, bottom - 2, card.w, 1), theme.edge)
        let where_ = units.distance(a.distance)
        let font = fonts.heading
        let w = canvas.text(where_, at: Point(card.x, bottom), font: font, urgent ? theme.danger : theme.accent)
        canvas.text(OverheadUnits.compass(a.bearing), at: Point(card.x + w + 5, bottom), font: font, ink)
        let lookAt = Point(card.x, bottom + 21)
        let look = "LOOK \(OverheadUnits.compass(a.bearing))"
        if a.isOnGround {
            canvas.text("ON THE GROUND", at: lookAt, font: fonts.tiny, theme.textDim)
        } else if let up = a.elevation, up < 80 {
            // The small font has no degree sign: a ring stands in for it.
            var x = lookAt.x + canvas.text("\(look), \(Int(up.rounded()))", at: lookAt, font: fonts.tiny, theme.textDim)
            canvas.ring(center: Point(x + 1, lookAt.y + 2), radius: 1.5, thickness: 1, startDegrees: 0, endDegrees: 360, theme.textDim)
            x += 8
            canvas.text("UP", at: Point(x, lookAt.y), font: fonts.tiny, theme.textDim)
        } else {
            canvas.text(a.elevation == nil ? look : "\(look), STRAIGHT UP", at: lookAt, font: fonts.tiny, theme.textDim, maxWidth: card.w)
        }
    }

    /// Nothing in range, no data yet, or none any more.
    private func drawQuiet(_ canvas: Canvas, _ context: RenderContext, _ side: Rect, _ snapshot: OverheadSnapshot) {
        let theme = context.theme, fonts = context.fonts
        let lost = snapshot.state == .lost
        let card = HUD.panel(canvas, context, side, title: lost ? "no data" : (snapshot.state == .waiting ? "listening" : "all clear"), tone: lost ? .warn : .dim)
        let mid = card.midX
        OverheadSprites.draw(canvas, context, shape: .airliner, center: Point(mid, card.y + 30), size: 34, heading: 45, lost ? theme.warn.faded(0.7) : theme.textDim.faded(0.8))
        let headline: String, body: String
        switch snapshot.state {
        case .waiting:
            headline = "Listening"
            body = snapshot.problem.map { "\(snapshot.service.rawValue): \($0). Trying again." } ?? "Asking \(snapshot.service.rawValue) what is up there."
        case .lost:
            headline = "No data"
            let age = snapshot.age.map { " for \(XFormat.duration($0))" } ?? ""
            body = "Nothing from \(snapshot.service.rawValue)\(age)" + (snapshot.problem.map { ": \($0)." } ?? ".") + " Trying again."
        default:
            headline = "Sky is quiet"
            body = "Nothing within \(snapshot.units.range(Double(range)))."
        }
        canvas.text(headline.uppercased(), at: Point(mid, card.y + 60), font: fonts.labelBold, lost ? theme.warn : theme.text, align: .center, maxWidth: card.w)
        canvas.paragraph(body, in: Rect(card.x, card.y + 82, card.w, 62), font: fonts.small, theme.textDim, align: .center, maxLines: 5)
        if let last = snapshot.lastSeen, snapshot.state != .waiting {
            let ago = max(0, context.date.timeIntervalSince(last.at))
            canvas.fill(Rect(card.x, card.maxY - 32, card.w, 1), theme.edge)
            canvas.text("LAST SEEN", at: Point(card.x, card.maxY - 27), font: fonts.tiny, theme.textDim)
            canvas.text("\(XFormat.duration(ago).uppercased()) AGO", at: Point(card.maxX, card.maxY - 27), font: fonts.tiny, theme.textDim, align: .right)
            canvas.text(last.name, at: Point(card.x, card.maxY - 17), font: fonts.labelBold, theme.text, maxWidth: card.w)
        }
    }

    /// The credit the data terms ask for, and how old the picture is.
    private func drawCredit(_ canvas: Canvas, _ context: RenderContext, _ snapshot: OverheadSnapshot) {
        let theme = context.theme, font = context.fonts.tiny
        let y = Display.height - 14
        // Ends clear of the backplate's corner.
        let right = 284
        let credit = "DATA \(snapshot.service.rawValue.uppercased())"
        guard let age = snapshot.age else {
            canvas.text(credit, at: Point(right, y), font: font, theme.textDim, align: .right)
            return
        }
        let old = snapshot.state == .stale || snapshot.state == .lost
        // While data is fresh the line says so and stays as it is; only
        // old data gets a ticking age.
        let text = old ? "\(XFormat.duration(age).uppercased()) OLD" : "LIVE"
        let w = font.width(of: text)
        canvas.text(text, at: Point(right, y), font: font, old ? theme.warn : theme.textDim, align: .right)
        canvas.fillCircle(center: Point(right - w - 6, y + 4), radius: 2.5, old ? theme.warn : theme.ok)
        canvas.text(credit, at: Point(right - w - 14, y), font: font, theme.textDim, align: .right)
    }

    // MARK: Setup

    /// No location yet: say what the page is, how to turn it on, and what
    /// turning it on sends where. It asks nobody anything until then.
    private func drawSetup(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme, fonts = context.fonts
        let card = HUD.panel(canvas, context, Rect(8, 30, 304, 200), title: "set your location", tone: .accent)
        OverheadSprites.draw(canvas, context, shape: .airliner, center: Point(card.x + 24, card.y + 26), size: 34, heading: 45, theme.accent)
        canvas.text("AIRCRAFT OVERHEAD", at: Point(card.x + 54, card.y + 6), font: fonts.labelBold, theme.text)
        canvas.paragraph(
            "Shows what flies above you right now. It needs to know where you are.",
            in: Rect(card.x + 54, card.y + 24, card.w - 54, 40), font: fonts.small, theme.textDim, maxLines: 3)
        let box = Rect(card.x, card.y + 70, card.w, 26)
        canvas.fillChamfered(box, cut: 4, theme.background)
        canvas.strokeChamfered(box, cut: 4, theme.edge)
        canvas.text("glancectl overhead set LAT LON", at: Point(box.midX, box.y + 6), font: fonts.mono, theme.accent, align: .center, maxWidth: box.w - 8)
        canvas.paragraph(
            "Off until you do. After that, adsb.fi is asked every 10 s while this page shows, with your location rounded to about 10 km and nothing else about you.",
            in: Rect(card.x, card.y + 104, card.w, 70), font: fonts.small, theme.textDim, maxLines: 5)
    }
}
