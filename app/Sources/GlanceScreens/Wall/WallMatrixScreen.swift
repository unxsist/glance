import Foundation
import GlanceCockpit
import GlanceCore

/// Digital rain over the whole wall. Drops fall behind the bezels too, so
/// in a wall of two rows a drop leaves the top board and arrives on the one
/// below exactly where and when it should. The hidden message (the time and
/// what the agents are doing) is spelled on glass only, skipping the bezels.
public final class WallMatrixScreen: WallScreen {
    public let id = "wall-matrix"
    public let title = "MATRIX"
    public let framesPerSecond = 10

    private let cockpit: CockpitStore?
    private let seed: UInt64
    private var rain: MatrixScreen?
    private var geometry: WallGeometry?

    public init(cockpit: CockpitStore?, seed: UInt64 = 1999) {
        self.cockpit = cockpit
        self.seed = seed
    }

    public func arrange(_ geometry: WallGeometry) {
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        let cols = (geometry.width + MatrixScreen.cellW - 1) / MatrixScreen.cellW
        let rows = (geometry.height + MatrixScreen.cellH - 1) / MatrixScreen.cellH
        // As dense as on one board: 30 drops per 40 columns.
        let rain = MatrixScreen(cockpit: cockpit, seed: seed, maxDrops: max(30, cols * 3 / 4), columns: cols, rows: rows)
        // The message goes across the middle of the top row of boards, on
        // cells wholly on glass.
        if let top = WallKit.rowBands(geometry).first {
            let row = (top.midY - MatrixScreen.cellH / 2) / MatrixScreen.cellH
            rain.messageRow = row
            let y = row * MatrixScreen.cellH
            let pictures = geometry.boards.compactMap { geometry.screens[$0] }.filter { $0.y <= y && y + MatrixScreen.cellH <= $0.maxY }
            rain.messageColumns = (0..<cols).filter { c in
                let x = c * MatrixScreen.cellW
                return pictures.contains { $0.x <= x && x + MatrixScreen.cellW <= $0.maxX }
            }
        }
        self.rain = rain
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        rain?.handle(gesture, context) ?? false
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        guard let rain else {
            canvas.clear(context.theme.background)
            return
        }
        rain.draw(canvas, context)
    }
}
