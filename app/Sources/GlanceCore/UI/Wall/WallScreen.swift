import Foundation

/// A page drawn once across a whole wall of boards. It is an ordinary
/// `Screen`, but its canvas is `WallGeometry.width` x `height` (bezels
/// included) instead of 320x240, and it is told where each board's picture
/// sits so it can keep text off the bezels. Taps arrive in wall coordinates.
/// Horizontal swipes belong to the wall (they change the wall page).
public protocol WallScreen: Screen {
    /// The arrangement changed (and before the first draw).
    func arrange(_ geometry: WallGeometry)
}

/// Helpers for drawing across a wall.
public enum WallKit {
    /// Each board's picture, in reading order.
    public static func screens(_ g: WallGeometry) -> [Rect] { g.boards.compactMap { g.screens[$0] } }

    /// The painted backplate once around the whole wall (corner brackets at
    /// its outer corners only), so the boards read as one instrument.
    public static func background(_ canvas: Canvas, _ context: RenderContext, _ g: WallGeometry, tone: HUD.Tone = .dim) {
        canvas.clear(context.theme.background)
        // Each row of boards gets its own plate: rows have only a thin gap
        // between them, and a plate per row keeps the brackets on the glass.
        for rect in rowBands(g) {
            _ = HUD.frame(canvas, context, "backplate", rect, tone: tone)
        }
    }

    /// One rect per row of boards, spanning its pictures.
    public static func rowBands(_ g: WallGeometry) -> [Rect] {
        var rows: [Int: Rect] = [:]
        for id in g.boards {
            guard let r = g.screens[id], let s = g.slot(id) else { continue }
            rows[s.row] = rows[s.row].map { $0.union(r) } ?? r
        }
        return rows.keys.sorted().compactMap { rows[$0] }
    }

    /// Draws `text` along the visible columns of a row, so letters that
    /// would fall behind a bezel move on to the next board instead
    /// (for text meant to be read rather than to line up physically).
    /// Returns the canvas x after the last letter.
    @discardableResult
    public static func flowText(_ canvas: Canvas, _ text: String, row y: Int, from x0: Int, font: Font, _ color: Color,
                                g: WallGeometry, spacing: Int = 0) -> Int {
        let pictures = screens(g).filter { $0.y <= y && y < $0.maxY }.sorted { $0.x < $1.x }
        var x = x0
        for ch in text {
            let s = String(ch)
            let w = font.width(of: s) + spacing
            // Move past a bezel when the letter would not fit on this picture.
            if let here = pictures.first(where: { $0.x <= x && x < $0.maxX }) {
                if x + w > here.maxX, let next = pictures.first(where: { $0.x >= here.maxX }) { x = next.x + 4 }
            } else if let next = pictures.first(where: { $0.x > x }) {
                x = next.x + 4
            }
            canvas.text(s, at: Point(x, y), font: font, color)
            x += w
        }
        return x
    }
}
