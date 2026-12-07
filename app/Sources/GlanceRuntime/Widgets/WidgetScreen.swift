import Foundation
import GlanceControl
import GlanceCore

/// A board page that shows a widget script's latest frame, or a readable
/// error page when the script fails. One per board; several screens can
/// share one `WidgetHost`.
public final class WidgetScreen: Screen {
    public let host: WidgetHost
    public let boardID: String
    public var id: String { host.pageID }
    public var title: String { host.title.uppercased() }

    private var cache: (version: Int, theme: String, bitmap: Bitmap)?

    public init(host: WidgetHost, boardID: String) {
        self.host = host
        self.boardID = boardID
    }

    /// Once a second while an error page counts down to the retry.
    public var framesPerSecond: Int {
        if case .failed = host.state { return 1 }
        if case .starting = host.state { return 2 }
        return 0
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let state = host.state
        if case .failed(let message, let retry) = state {
            drawError(canvas, context, message: message, retry: retry)
            return
        }
        let (program, version) = host.program
        guard let program else {
            drawStarting(canvas, context)
            return
        }
        if let cache, cache.version == version, cache.theme == context.theme.name {
            canvas.draw(cache.bitmap, at: Point(0, 0))
            return
        }
        let layer = Canvas(width: canvas.width, height: canvas.height)
        HUD.background(layer, context)
        _ = program.execute(layer, context)
        cache = (version, context.theme.name, layer.bitmap)
        canvas.draw(layer.bitmap, at: Point(0, 0))
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        var event: [(String, JSONValue?)] = [("board", .string(boardID)), ("t", .number((context.time * 1000).rounded() / 1000))]
        switch gesture {
        case .tap(let p):
            event = [("type", .string("tap")), ("x", JSONValue(p.x)), ("y", JSONValue(p.y))] + event
        case .longPress(let p):
            event = [("type", .string("longpress")), ("x", JSONValue(p.x)), ("y", JSONValue(p.y))] + event
        case .swipe(let direction, let from):
            let name: String
            switch direction {
            case .up: name = "up"
            case .down: name = "down"
            case .left: name = "left"
            case .right: name = "right"
            }
            event = [("type", .string("swipe")), ("direction", .string(name)), ("x", JSONValue(from.x)), ("y", JSONValue(from.y))] + event
        }
        host.send(touch: .object(event))
        return true
    }

    // MARK: States

    private func drawStarting(_ canvas: Canvas, _ context: RenderContext) {
        HUD.background(canvas, context)
        HUD.header(canvas, context, title: host.title)
        let fonts = context.fonts, theme = context.theme
        let dots = String(repeating: ".", count: Int(context.time * 2) % 4)
        canvas.text("STARTING" + dots, at: Point(Display.width / 2, 100), font: fonts.titleLarge, theme.textDim, align: .center)
        canvas.text(host.url.lastPathComponent, at: Point(Display.width / 2, 134), font: fonts.small, theme.textDim, align: .center, maxWidth: 280)
    }

    private func drawError(_ canvas: Canvas, _ context: RenderContext, message: String, retry: Date) {
        let fonts = context.fonts, theme = context.theme
        HUD.background(canvas, context)
        let body = HUD.header(canvas, context, title: host.title, trailing: context.attention > 0 ? nil : "WIDGET ERROR")
        let seconds = Int(max(0, retry.timeIntervalSinceNow).rounded(.up))
        let hint = seconds > 0 ? "RETRY IN \(seconds)S · TAP TO RETRY NOW" : "TAP TO RETRY"
        // Bottom 8 px stay clear for the deck's page dots.
        let panelRect = Rect(6, body.y + 4, Display.width - 12, Display.height - 10 - body.y - 4)
        let panel = HUD.panel(canvas, context, panelRect, title: "error", tone: .danger, highlighted: true)
        let small = fonts.small
        let footerY = panel.maxY - small.lineHeight - 2
        canvas.text(host.url.lastPathComponent, at: Point(panel.x + 6, footerY), font: small, theme.textDim, maxWidth: 120)
        canvas.text(hint, at: Point(panel.maxX - 6, footerY), font: small, theme.warn, align: .right)
        let inner = Rect(panel.x, panel.y, panel.w, footerY - 4 - panel.y)
        var y = inner.y + 2
        let lines = canvas.paragraph(message, in: Rect(inner.x + 6, y, inner.w - 12, 48), font: fonts.label, theme.text, maxLines: 3)
        y += lines * fonts.label.lineHeight + 6
        let stderr = host.stderrTail
        guard !stderr.isEmpty, y < inner.maxY - 12 else { return }
        canvas.fill(Rect(inner.x + 6, y, inner.w - 12, 1), theme.edge)
        y += 4
        let font = fonts.small
        let available = (inner.maxY - y) / font.lineHeight
        for line in stderr.suffix(max(0, available)) {
            canvas.text(line, at: Point(inner.x + 6, y), font: font, theme.textDim, maxWidth: inner.w - 12)
            y += font.lineHeight
        }
    }
}
