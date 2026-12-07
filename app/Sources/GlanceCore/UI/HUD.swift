import Foundation

/// The shared look of every screen: panels, buttons, bars, gauges. Screens
/// compose these instead of drawing chrome themselves, so the whole deck
/// stays consistent and can be re-skinned in one place.
///
/// Every function draws inside the rect it is given and reads colours from
/// `context.theme`.
public enum HUD {
    public enum Tone: Sendable {
        case accent, accent2, ok, warn, danger, dim

        public func color(_ theme: Theme) -> Color {
            switch self {
            case .accent: return theme.accent
            case .accent2: return theme.accent2
            case .ok: return theme.ok
            case .warn: return theme.warn
            case .danger: return theme.danger
            case .dim: return theme.textDim
            }
        }
    }

    // MARK: Backgrounds and frames

    /// Full-screen backdrop: flat dark fill (it compresses to almost
    /// nothing on the wire) with the painted backplate's corner brackets.
    /// Without art: a faint grid.
    public static func background(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme
        canvas.clear(theme.background)
        if art(context, "backplate") != nil {
            backplate(canvas, context, tone: .dim)
            return
        }
        var x = 0
        while x < canvas.width {
            canvas.fill(Rect(x, 0, 1, canvas.height), theme.edge.faded(0.22))
            x += 20
        }
        var y = 0
        while y < canvas.height {
            canvas.fill(Rect(0, y, canvas.width, 1), theme.edge.faded(0.22))
            y += 20
        }
    }

    /// Title strip across the top of a screen. Returns the area left below it.
    @discardableResult
    public static func header(_ canvas: Canvas, _ context: RenderContext, title: String, trailing: String? = nil) -> Rect {
        let theme = context.theme
        let bar = Rect(0, 0, canvas.width, 22)
        if let content = frame(canvas, context, "header", bar) {
            canvas.text(title.uppercased(), at: Point(content.x, 4), font: context.fonts.title, theme.text, maxWidth: content.w - 60)
            // The deck's "needs you" marker owns the top-right corner while it
            // is showing, and the header art has an ornament there otherwise.
            if let trailing, context.attention == 0 {
                canvas.text(trailing, at: Point(content.maxX - 14, 5), font: context.fonts.small, theme.textDim, align: .right)
            }
            return Rect(0, bar.maxY, canvas.width, canvas.height - bar.maxY)
        }
        canvas.gradient(bar, from: theme.accent.faded(0.22), to: theme.accent.faded(0.04))
        canvas.fill(Rect(0, bar.maxY - 1, canvas.width, 1), theme.accent.faded(0.8))
        canvas.fill(Rect(0, 0, 3, bar.h), theme.accent)
        canvas.text(title.uppercased(), at: Point(9, 3), font: context.fonts.title, theme.text)
        if let trailing, context.attention == 0 {
            canvas.text(trailing, at: Point(canvas.width - 6, 5), font: context.fonts.small, theme.textDim, align: .right)
        }
        return Rect(0, bar.maxY, canvas.width, canvas.height - bar.maxY)
    }

    /// Raised panel with cut corners and an optional caption on its top edge.
    /// `highlighted` lights the frame (selection); highlighted with tone
    /// `.warn` or `.danger` uses the alert frame with hazard marks.
    /// Returns the content area inside the panel.
    @discardableResult
    public static func panel(
        _ canvas: Canvas, _ context: RenderContext, _ rect: Rect,
        title: String? = nil, tone: Tone = .accent, highlighted: Bool = false
    ) -> Rect {
        let theme = context.theme
        let line = tone.color(theme)
        let alert = highlighted && (tone == .warn || tone == .danger)
        if var content = frame(canvas, context, alert ? "panel-alert" : (highlighted ? "panel-hi" : "panel"), rect, tone: tone) {
            if let title {
                canvas.text(title.uppercased(), at: Point(content.x + 8, content.y), font: context.fonts.tiny, line, maxWidth: content.w - 10)
                _ = content.sliceTop(10)
            }
            return content
        }
        if highlighted {
            canvas.glow(line, radius: 4, strength: 0.9) { $0.strokeChamfered(rect, cut: 6, .white, corners: [.topLeft, .bottomRight], width: 2) }
        }
        canvas.fillChamfered(rect, cut: 6, theme.panel.alpha(235), corners: [.topLeft, .bottomRight])
        canvas.strokeChamfered(rect, cut: 6, highlighted ? line : theme.edge, corners: [.topLeft, .bottomRight])
        // Accent tick on the top-left edge.
        canvas.fill(Rect(rect.x + 8, rect.y, 18, 1), line)
        var content = rect.inset(dx: 6, dy: 5)
        if let title {
            canvas.text(title.uppercased(), at: Point(rect.x + 8, rect.y + 3), font: context.fonts.tiny, line)
            _ = content.sliceTop(9)
        }
        return content
    }

    // MARK: Controls

    /// Touch button. Keep them at least 44 px tall: resistive panels are imprecise.
    public static func button(
        _ canvas: Canvas, _ context: RenderContext, _ rect: Rect,
        label: String, tone: Tone = .accent, pressed: Bool = false, enabled: Bool = true
    ) {
        let theme = context.theme
        let color = enabled ? tone.color(theme) : theme.textDim
        let lit = pressed && enabled
        if frame(canvas, context, lit ? "button-pressed" : "button", rect, tone: enabled ? tone : .dim) != nil {
            let font = context.fonts.labelBold
            canvas.text(
                label.uppercased(), at: Point(rect.midX, rect.midY - font.lineHeight / 2), font: font,
                lit ? theme.background : color, align: .center, maxWidth: rect.w - 16
            )
            return
        }
        if pressed, enabled {
            canvas.glow(color, radius: 5, strength: 1) { $0.fillChamfered(rect, cut: 7, .white) }
        }
        canvas.fillChamfered(rect, cut: 7, pressed && enabled ? color : color.faded(0.14))
        canvas.strokeChamfered(rect, cut: 7, color.faded(enabled ? 1 : 0.5))
        let font = context.fonts.labelBold
        canvas.text(
            label.uppercased(), at: Point(rect.midX, rect.midY - font.lineHeight / 2), font: font,
            pressed && enabled ? theme.background : color, align: .center, maxWidth: rect.w - 8
        )
    }

    /// Small filled tag, e.g. a state name. Returns its width.
    @discardableResult
    public static func badge(_ canvas: Canvas, _ context: RenderContext, at point: Point, text: String, tone: Tone = .accent) -> Int {
        let font = context.fonts.tiny
        let width = font.width(of: text.uppercased()) + 8
        let rect = Rect(point.x, point.y, width, font.lineHeight + 4)
        if frame(canvas, context, "chip", rect, tone: tone) == nil {
            canvas.fillChamfered(rect, cut: 3, tone.color(context.theme), corners: [.topLeft, .bottomRight])
        }
        canvas.text(text.uppercased(), at: Point(rect.x + 4, rect.y + 2), font: font, context.theme.background)
        return width
    }

    /// Status light. `pulsing` makes it breathe.
    public static func dot(_ canvas: Canvas, _ context: RenderContext, center: Point, tone: Tone, pulsing: Bool = false) {
        let color = tone.color(context.theme)
        let level = pulsing ? 0.35 + 0.65 * context.pulse() : 1
        canvas.fillCircle(center: center, radius: 6, color.faded(0.25 * level), mode: .add)
        canvas.fillCircle(center: center, radius: 3, color.faded(level))
    }

    // MARK: Data

    /// Horizontal bar, `value` 0...1, drawn as segments.
    public static func bar(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, value: Double, tone: Tone = .accent, segments: Int = 20) {
        let theme = context.theme
        let color = tone.color(theme)
        let gap = 1
        var rect = rect
        // A painted recessed track around the segments when the bar is tall enough
        // (10 px or more); thinner bars stay plain segments.
        if rect.h >= 10, let inner = frame(canvas, context, "track", rect, tone: .dim) {
            rect = inner
        }
        let lit = Int((max(0, min(1, value)) * Double(segments)).rounded())
        for i in 0..<segments {
            // Spread the rounding remainder so the segments fill the bar exactly.
            let x0 = rect.x + i * (rect.w + gap) / segments
            let x1 = rect.x + (i + 1) * (rect.w + gap) / segments - gap
            let cell = Rect(x0, rect.y, max(1, x1 - x0), rect.h)
            canvas.fill(cell, i < lit ? color : theme.edge.faded(0.6))
        }
    }

    /// Line chart of recent values, newest on the right, filled underneath.
    /// `values` are scaled to `maxValue` (or their own maximum).
    public static func sparkline(
        _ canvas: Canvas, _ context: RenderContext, _ rect: Rect,
        values: [Double], tone: Tone = .accent, maxValue: Double? = nil
    ) {
        guard values.count > 1, rect.w > 2, rect.h > 2 else { return }
        let color = tone.color(context.theme)
        let top = max(maxValue ?? values.max() ?? 1, 0.0001)
        let points: [Point] = values.enumerated().map { i, value in
            let x = rect.x + i * (rect.w - 1) / (values.count - 1)
            let y = rect.maxY - 1 - Int((max(0, min(1, value / top)) * Double(rect.h - 1)).rounded())
            return Point(x, y)
        }
        canvas.withClip(rect) {
            canvas.fillPolygon(points + [Point(rect.maxX - 1, rect.maxY), Point(rect.x, rect.maxY)], color.faded(0.16))
            canvas.polyline(points, color, width: 1.4)
        }
    }

    /// Ring gauge, `value` 0...1, sweeping 270 degrees from bottom-left.
    /// The centre is left free for a label.
    public static func gauge(
        _ canvas: Canvas, _ context: RenderContext, center: Point, radius: Double,
        value: Double, tone: Tone = .accent, thickness: Double = 5
    ) {
        let theme = context.theme
        let color = tone.color(theme)
        let start = 225.0, sweep = 270.0
        // Painted bezel ring with tick marks, just outside the arc.
        if let bezel = art(context, "gauge") {
            let r = Int((radius + thickness / 2 + 4).rounded())
            canvas.draw(bezel, in: Rect(center.x - r, center.y - r, 2 * r, 2 * r), ramp: ramp(.dim, theme))
        }
        canvas.ring(center: center, radius: radius, thickness: thickness, startDegrees: start, endDegrees: start + sweep, theme.edge.faded(0.7))
        let lit = sweep * max(0, min(1, value))
        if lit > 0.5 {
            canvas.glow(color, radius: 3, strength: 0.8) {
                $0.ring(center: center, radius: radius, thickness: thickness, startDegrees: start, endDegrees: start + lit, .white)
            }
            canvas.ring(center: center, radius: radius, thickness: thickness, startDegrees: start, endDegrees: start + lit, color)
        }
    }

    /// Label above a value, the standard readout pair.
    public static func stat(_ canvas: Canvas, _ context: RenderContext, at point: Point, label: String, value: String, tone: Tone = .accent) {
        canvas.text(label.uppercased(), at: point, font: context.fonts.tiny, context.theme.textDim)
        canvas.text(value, at: Point(point.x, point.y + 9), font: context.fonts.heading, tone.color(context.theme))
    }

    // MARK: Overlays

    /// The "an agent needs you" marker the deck draws on every page.
    public static func attentionMarker(_ canvas: Canvas, _ context: RenderContext, count: Int) {
        let theme = context.theme
        let rect = Rect(canvas.width - 36, 3, 32, 16)
        let level = 0.45 + 0.55 * context.pulse(period: 0.9)
        canvas.glow(theme.warn, radius: 5, strength: level) { $0.fillChamfered(rect, cut: 4, .white) }
        if frame(canvas, context, "chip", rect, tone: .warn) == nil {
            canvas.fillChamfered(rect, cut: 4, theme.warn)
        }
        canvas.text("!\(count)", at: Point(rect.midX, rect.y + 1), font: context.fonts.labelBold, theme.background, align: .center)
    }
}
