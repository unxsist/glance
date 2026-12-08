import Foundation
import GlanceCore

/// Painted parts of the deck and now-playing pages: machined key caps
/// (idle, lit, pressed), the artwork window, the display window and the
/// volume knob. Greyscale art re-coloured per theme like the rest of the
/// HUD kit, with code fallbacks when an image is missing.
enum DeskKit {
    /// The icons this feature added to the painted set (`HUD.iconNames`
    /// includes them).
    static let iconNames: [String] = [
        "play", "pause", "next", "previous", "volume", "mute", "mic", "mic-off", "camera", "camera-off", "music", "shuffle",
        "lamp", "power", "home", "browser", "git", "deploy", "timer", "folder", "code", "keyboard", "monitor", "brightness",
        "repeat", "record", "bug", "coffee", "chat", "mail", "calendar", "fan", "plug", "bulb", "headphones", "test",
    ]

    enum CapState { case idle, lit, pressed }

    /// A key cap filling `rect`. Returns the face (where icon and text go).
    @discardableResult
    static func keycap(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, state: CapState, tone: HUD.Tone) -> Rect {
        let name: String
        switch state {
        case .idle: name = "key"
        case .lit: name = "key-lit"
        case .pressed: name = "key-pressed"
        }
        // Idle caps are neutral (the icon carries the colour); a second tinted
        // pass looked nice but cost ~3 KB per repaint.
        if let face = HUD.frame(canvas, context, name, rect, tone: state == .idle ? .dim : tone) {
            return face
        }
        HUD.button(canvas, context, rect, label: "", tone: tone, pressed: state != .idle)
        return rect.inset(dx: 8, dy: 6)
    }

    /// The colour text and icons take on a cap in `state`.
    static func ink(_ state: CapState, tone: HUD.Tone, _ theme: Theme) -> Color {
        switch state {
        case .idle: return theme.text
        case .lit: return tone.color(theme).mixed(with: .white, 0.25)
        case .pressed: return theme.background
        }
    }

    /// The recessed display window. Returns the glass.
    @discardableResult
    static func lcd(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, tone: HUD.Tone = .accent) -> Rect {
        if let glass = HUD.frame(canvas, context, "lcd", rect, tone: tone) { return glass }
        canvas.fillChamfered(rect, cut: 4, context.theme.background)
        canvas.strokeChamfered(rect, cut: 4, context.theme.edge)
        return rect.inset(dx: 6, dy: 4)
    }

    /// The machined window around cover art, drawn over the art.
    static func artBezel(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, tone: HUD.Tone = .dim) {
        if HUD.frame(canvas, context, "art-bezel", rect, tone: tone) == nil {
            canvas.strokeChamfered(rect, cut: 8, context.theme.edge, width: 2)
        }
    }

    /// The opening inside the bezel at `rect`, where the art goes.
    static func artOpening(_ context: RenderContext, _ rect: Rect) -> Rect {
        HUD.art(context, "art-bezel") == nil ? rect.inset(3) : HUD.slice(context, "art-bezel").content(of: rect)
    }

    /// The volume knob with its level as a lit arc around it.
    static func knob(_ canvas: Canvas, _ context: RenderContext, center: Point, radius: Int, level: Double?, tone: HUD.Tone) {
        let theme = context.theme
        let r = Double(radius)
        canvas.ring(center: center, radius: r + 4, thickness: 3, startDegrees: 225, endDegrees: 495, theme.edge.faded(0.7))
        if let level, level > 0.005 {
            canvas.ring(center: center, radius: r + 4, thickness: 3, startDegrees: 225, endDegrees: 225 + 270 * min(1, level), tone.color(theme))
        }
        let box = Rect(center.x - radius, center.y - radius, radius * 2, radius * 2)
        if let image = HUD.art(context, "knob") {
            canvas.draw(image, in: box, ramp: HUD.ramp(.dim, theme))
        } else {
            canvas.fillCircle(center: center, radius: r, theme.panel)
            canvas.ring(center: center, radius: r - 1, thickness: 2, startDegrees: 0, endDegrees: 360, theme.edge)
        }
        // The pointer: a short bright line at the level's angle.
        let angle = 225 + 270 * min(1, max(0, level ?? 0))
        let tip = XKit.polar(center, r * 0.72, degrees: angle)
        let base = XKit.polar(center, r * 0.32, degrees: angle)
        canvas.line(from: base, to: tip, level == nil ? theme.textDim : tone.color(theme), width: 2)
    }

    /// A thin indeterminate sweep along the bottom of `rect` (work in progress).
    static func sweep(_ canvas: Canvas, _ context: RenderContext, _ rect: Rect, tone: HUD.Tone) {
        let theme = context.theme
        let track = Rect(rect.x, rect.maxY - 3, rect.w, 3)
        canvas.fill(track, theme.background.faded(0.8))
        let phase = (context.time / 1.1).truncatingRemainder(dividingBy: 1)
        let w = max(8, rect.w / 3)
        let x = rect.x - w + Int(Double(rect.w + w) * phase)
        canvas.withClip(track) { canvas.fill(Rect(x, track.y, w, 3), tone.color(theme)) }
    }
}
