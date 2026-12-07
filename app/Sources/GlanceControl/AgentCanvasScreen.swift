import Foundation
import GlanceCore

/// Shows the latest drawing an agent sent. The drawing owns the whole
/// 320x240 page; it starts on the HUD backdrop unless it clears it.
public final class AgentCanvasScreen: Screen {
    public static let screenID = "agent-canvas"
    public let id = AgentCanvasScreen.screenID
    public let title = "CANVAS"

    public private(set) var program: DrawProgram?
    /// Who drew it and when, for the empty state and the API.
    public private(set) var source: String?
    public private(set) var updated: Date?

    // Drawings are re-executed only when the theme changes; the result is cached.
    private var cache: (theme: String, bitmap: Bitmap)?

    public init(program: DrawProgram? = nil, source: String? = nil) {
        self.program = program
        self.source = source
        self.updated = program == nil ? nil : Date()
    }

    /// Replaces the drawing. Returns problems found while drawing it.
    @discardableResult
    public func show(_ program: DrawProgram, source: String? = nil, context: RenderContext = RenderContext()) -> [DrawIssue] {
        self.program = program
        self.source = source
        self.updated = Date()
        let (bitmap, issues) = render(program, context)
        cache = (context.theme.name, bitmap)
        return issues
    }

    public func clear() {
        program = nil
        cache = nil
        updated = nil
    }

    private func render(_ program: DrawProgram, _ context: RenderContext) -> (Bitmap, [DrawIssue]) {
        let canvas = Canvas(width: Display.width, height: Display.height)
        HUD.background(canvas, context)
        let issues = program.execute(canvas, context)
        return (canvas.bitmap, issues)
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        guard let program else {
            drawEmpty(canvas, context)
            return
        }
        if cache?.theme != context.theme.name {
            cache = (context.theme.name, render(program, context).0)
        }
        canvas.draw(cache!.bitmap, at: Point(0, 0))
    }

    private func drawEmpty(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme, fonts = context.fonts
        HUD.background(canvas, context)
        HUD.header(canvas, context, title: "Canvas")
        let r = Rect(30, 70, 260, 100)
        canvas.strokeChamfered(r, cut: 8, theme.edge, corners: [.topLeft, .bottomRight])
        canvas.text("NOTHING DRAWN", at: Point(r.midX, r.y + 20), font: fonts.titleLarge, theme.textDim, align: .center)
        canvas.paragraph(
            "Agents draw diagrams, posters and pixel art here.", in: Rect(r.x + 16, r.y + 50, r.w - 32, 40),
            font: fonts.labelSmall, theme.textDim, align: .center
        )
    }
}
