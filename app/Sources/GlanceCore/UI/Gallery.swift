import Foundation

/// Every screen with sample data, for the simulator, screenshots and tests.
/// A screen that is not listed here cannot be rendered by `glance-sim`.
public enum Gallery {
    public struct Entry {
        public var id: String
        public var summary: String
        public var make: () -> Screen

        public init(_ id: String, _ summary: String, _ make: @escaping () -> Screen) {
            self.id = id
            self.summary = summary
            self.make = make
        }
    }

    /// Each feature area adds its own static list in its own file and is
    /// concatenated here, so areas do not edit each other's entries.
    public static var all: [Entry] {
        kitEntries
    }

    public static func entry(_ id: String) -> Entry? {
        all.first { $0.id == id }
    }

    static let kitEntries: [Entry] = [
        Entry("kit", "HUD kit sampler: every shared widget on one page") { KitDemoScreen() }
    ]
}

/// Shows each HUD widget once. The reference page for the shared look.
final class KitDemoScreen: Screen {
    let id = "kit"
    let title = "KIT"
    let framesPerSecond = 10
    private var pressed: Point?

    func setPressed(_ point: Point?) { pressed = point }

    func draw(_ canvas: Canvas, _ context: RenderContext) {
        let fonts = context.fonts
        HUD.background(canvas, context)
        var area = HUD.header(canvas, context, title: "Glance kit", trailing: "v0").inset(6)
        _ = area.sliceBottom(4)

        var top = area.sliceTop(92)
        let left = HUD.panel(canvas, context, top.sliceLeft(150), title: "panel", highlighted: true)
        canvas.text("Body 8x16 text", at: Point(left.x, left.y), font: fonts.body, context.theme.text)
        canvas.text("small 6x12 · mono tail", at: Point(left.x, left.y + 17), font: fonts.small, context.theme.textDim)
        HUD.bar(canvas, context, Rect(left.x, left.y + 33, left.w, 6), value: 0.62)
        HUD.sparkline(
            canvas, context, Rect(left.x, left.y + 43, left.w, 26),
            values: (0..<40).map { 0.5 + 0.4 * sin(Double($0) / 4 + context.time) + 0.1 * sin(Double($0) * 1.7) }, tone: .accent2
        )

        _ = top.sliceLeft(6)
        let right = HUD.panel(canvas, context, top, title: "gauge", tone: .accent2)
        let center = Point(right.x + 34, right.midY + 2)
        HUD.gauge(canvas, context, center: center, radius: 26, value: 0.72, tone: .accent2)
        canvas.text("72", at: Point(center.x, center.y - 10), font: fonts.titleLarge, context.theme.text, align: .center)
        HUD.stat(canvas, context, at: Point(right.x + 72, right.y + 2), label: "burn", value: "$4.20/h", tone: .warn)
        HUD.dot(canvas, context, center: Point(right.x + 76, right.y + 46), tone: .ok, pulsing: true)
        canvas.text("live", at: Point(right.x + 86, right.y + 40), font: fonts.small, context.theme.text)
        HUD.badge(canvas, context, at: Point(right.x + 72, right.y + 56), text: "needs you", tone: .warn)

        _ = area.sliceTop(6)
        canvas.text("12:48", at: Point(area.x, area.y - 2), font: fonts.displayLarge, context.theme.accent)
        canvas.text("Display · Orbitron", at: Point(area.x + 150, area.y + 4), font: fonts.label, context.theme.text)
        canvas.text("Label · Chakra Petch", at: Point(area.x + 150, area.y + 22), font: fonts.labelSmall, context.theme.textDim)

        var buttons = area.sliceBottom(46)
        let allow = buttons.sliceLeft((buttons.w - 6) / 2)
        _ = buttons.sliceLeft(6)
        HUD.button(canvas, context, allow, label: "Allow", tone: .ok, pressed: pressed.map(allow.contains) ?? false)
        HUD.button(canvas, context, buttons, label: "Deny", tone: .danger, pressed: pressed.map(buttons.contains) ?? false)
    }
}
