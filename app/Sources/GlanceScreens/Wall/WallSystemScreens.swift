import Foundation
import GlanceControl
import GlanceCore

/// "Every board its own pages" as a page of the wall: each board's own
/// picture in its place. The wall shows it only while sliding to or from a
/// spanning page, or while it lights up all boards at once; the rest of the
/// time the boards draw themselves.
public final class WallSplitScreen: WallScreen {
    public let id = "split"
    public let title = "BOARDS"
    private var geometry: WallGeometry?
    /// A board's own picture at a time, or nil (black).
    public var picture: (String, Double, Date) -> Bitmap?

    public init(picture: @escaping (String, Double, Date) -> Bitmap?) {
        self.picture = picture
    }

    public func arrange(_ geometry: WallGeometry) { self.geometry = geometry }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        canvas.clear(context.theme.background)
        guard let g = geometry else { return }
        for id in g.boards {
            guard let r = g.screens[id] else { continue }
            if let image = picture(id, context.time, context.date) {
                canvas.draw(image, at: Point(r.x, r.y))
                for p in image.photoRegions { canvas.markPhoto(p.offset(r.x, r.y)) }
            } else {
                canvas.fill(r, .black)
            }
        }
    }
}

/// Video pushed through the control API (`glancectl --board wall play`),
/// stretched over the whole wall, bezels included, so it lines up.
public final class WallVideoScreen: WallScreen {
    public static let pageID = "wall-video"
    public let id = WallVideoScreen.pageID
    public let title = "VIDEO"
    public private(set) var frame: Bitmap?
    public private(set) var frames = 0
    private var geometry: WallGeometry?

    public init() {}

    public func arrange(_ geometry: WallGeometry) { self.geometry = geometry }

    public func show(_ bitmap: Bitmap) {
        frame = bitmap
        frames += 1
    }

    public func stop() {
        frame = nil
        frames = 0
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        canvas.clear(.black)
        guard let frame else {
            canvas.text("WAITING FOR VIDEO", at: Point(canvas.width / 2, canvas.height / 2 - 8), font: context.fonts.title,
                        context.theme.textDim, align: .center)
            return
        }
        let f = frame.width == canvas.width && frame.height == canvas.height
            ? frame : frame.fitted(width: canvas.width, height: canvas.height, allowUpscale: true)
        let at = Point((canvas.width - f.width) / 2, (canvas.height - f.height) / 2)
        canvas.draw(f, at: at)
        canvas.markPhoto(Rect(at.x, at.y, f.width, f.height))
    }
}

/// What one board shows while a wall is being arranged by tapping, or while
/// boards identify themselves.
public struct ArrangeState: Equatable, Sendable {
    public var name: String
    /// Place in the wall, from 1, once tapped (or while identifying).
    public var position: Int?
    public var count: Int
    public var columns: Int?
    public var flipped: Bool
    /// Identify only: no buttons, no "tap me".
    public var identifying: Bool

    public init(name: String, position: Int?, count: Int, columns: Int? = nil, flipped: Bool = false, identifying: Bool = false) {
        self.name = name
        self.position = position
        self.count = count
        self.columns = columns
        self.flipped = flipped
        self.identifying = identifying
    }
}

/// The per-board arrangement page: tap the boards in reading order.
public final class ArrangeBoardScreen: Screen {
    public let id = "wall-arrange"
    public let title = "ARRANGE"
    public var state: ArrangeState
    private var pressed: Point?
    public static let flipRect = Rect(8, 188, 100, 44)
    public static let doneRect = Rect(212, 188, 100, 44)

    public init(state: ArrangeState) { self.state = state }

    public var framesPerSecond: Int { state.position == nil && !state.identifying ? 4 : 0 }

    public func setPressed(_ point: Point?) { pressed = point }

    /// What a tap at `point` means.
    public enum Action: Equatable { case pick, flip, done }

    public func action(at point: Point) -> Action {
        if !state.identifying {
            if ArrangeBoardScreen.flipRect.contains(point) { return .flip }
            if ArrangeBoardScreen.doneRect.contains(point), state.position != nil { return .done }
        }
        return .pick
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme, fonts = context.fonts
        HUD.background(canvas, context)
        HUD.header(canvas, context, title: state.identifying ? "This board" : "Arrange wall", trailing: state.name.uppercased())
        let body = Rect(0, 24, 320, 160)
        if let position = state.position {
            let big = fonts.numeralHuge
            let text = String(position)
            canvas.text(text, at: Point(body.midX, body.y + 22), font: big, theme.accent, align: .center)
            let where_ = ArrangeBoardScreen.placeName(position, count: state.count, columns: state.columns)
            canvas.text(where_, at: Point(body.midX, body.y + 118), font: fonts.titleLarge, theme.text, align: .center)
            if !state.identifying {
                canvas.text("TAP AGAIN TO UNDO", at: Point(body.midX, body.y + 144), font: fonts.tiny, theme.textDim, align: .center)
            }
        } else {
            // Waiting to be tapped: a breathing target.
            let lit = context.pulse(period: 1.4)
            let ring = Rect(body.midX - 54, body.y + 14, 108, 108)
            canvas.strokeChamfered(ring, cut: 14, theme.accent.faded(0.35 + 0.65 * lit), width: 2)
            canvas.text("TAP", at: Point(body.midX, body.y + 50), font: fonts.displayLarge, theme.accent, align: .center)
            let rows = state.columns.map { (state.count + $0 - 1) / max(1, $0) } ?? 1
            let line = rows > 1 ? "LEFT TO RIGHT, TOP ROW FIRST" : "THE BOARDS FROM LEFT TO RIGHT"
            canvas.text(line, at: Point(body.midX, body.y + 132), font: fonts.small, theme.text, align: .center)
            canvas.text("\(state.count) BOARDS", at: Point(body.midX, body.y + 148), font: fonts.tiny, theme.textDim, align: .center)
        }
        guard !state.identifying else { return }
        HUD.button(canvas, context, ArrangeBoardScreen.flipRect, label: state.flipped ? "UNFLIP" : "FLIP", tone: .accent2,
                   pressed: pressed.map(ArrangeBoardScreen.flipRect.contains) ?? false)
        if state.position != nil {
            HUD.button(canvas, context, ArrangeBoardScreen.doneRect, label: "DONE", tone: .ok,
                       pressed: pressed.map(ArrangeBoardScreen.doneRect.contains) ?? false)
        } else {
            canvas.text("FLIP IF UPSIDE DOWN", at: Point(ArrangeBoardScreen.flipRect.maxX + 8, 205), font: fonts.tiny, theme.textDim)
        }
    }

    /// "LEFT", "MIDDLE", "RIGHT", "TOP LEFT", ... for a place in the wall.
    public static func placeName(_ position: Int, count: Int, columns: Int?) -> String {
        let cols = max(1, columns ?? count)
        let rows = (count + cols - 1) / cols
        let i = position - 1
        let c = i % cols, r = i / cols
        func horizontal() -> String {
            if cols == 1 { return "" }
            if c == 0 { return "LEFT" }
            if c == cols - 1 { return "RIGHT" }
            return cols == 3 ? "MIDDLE" : "\(c + 1) FROM LEFT"
        }
        var parts: [String] = []
        if rows > 1 { parts.append(r == 0 ? "TOP" : r == rows - 1 ? "BOTTOM" : "ROW \(r + 1)") }
        let h = horizontal()
        if !h.isEmpty { parts.append(h) }
        return parts.isEmpty ? "ONLY BOARD" : parts.joined(separator: " ")
    }
}

/// A test card across the wall to set the spacing with the boards in front
/// of you: diagonals, a circle and a grid that only run straight across the
/// bezels when the spacing is right. Tap the - and + keys until they do.
public final class WallAlignScreen: WallScreen {
    public static let pageID = "wall-align"
    public let id = WallAlignScreen.pageID
    public let title = "ALIGN"
    private var geometry: WallGeometry?
    private var pressed: Point?
    /// Changes the spacing by (x, y) millimetres.
    public var adjust: ((Double, Double) -> Void)?
    /// Leaves the test card.
    public var finish: (() -> Void)?

    public init() {}

    public func arrange(_ geometry: WallGeometry) { self.geometry = geometry }

    public func setPressed(_ point: Point?) { pressed = point }

    struct Key { var rect: Rect; var label: String; var action: () -> Void }

    private func keys() -> [Key] {
        guard let g = geometry else { return [] }
        let order = g.boards.compactMap { id in g.screens[id].map { (id, $0) } }
        guard let first = order.first?.1 else { return [] }
        var keys: [Key] = []
        let y = first.maxY - 50
        keys.append(Key(rect: Rect(first.x + 8, y, 60, 44), label: "-", action: { [weak self] in self?.adjust?(-0.5, 0) }))
        keys.append(Key(rect: Rect(first.x + 74, y, 60, 44), label: "+", action: { [weak self] in self?.adjust?(0.5, 0) }))
        if g.layout.rows > 1, let lower = order.first(where: { g.slot($0.0)?.row == 1 })?.1 {
            keys.append(Key(rect: Rect(lower.x + 8, lower.maxY - 50, 60, 44), label: "-", action: { [weak self] in self?.adjust?(0, -0.5) }))
            keys.append(Key(rect: Rect(lower.x + 74, lower.maxY - 50, 60, 44), label: "+", action: { [weak self] in self?.adjust?(0, 0.5) }))
        }
        if let last = order.last?.1 {
            keys.append(Key(rect: Rect(last.maxX - 108, last.maxY - 50, 100, 44), label: "DONE", action: { [weak self] in self?.finish?() }))
        }
        return keys
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap(let p) = gesture, let key = keys().first(where: { $0.rect.contains(p) }) else { return false }
        key.action()
        return true
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let theme = context.theme, fonts = context.fonts
        canvas.clear(theme.background)
        guard let g = geometry else { return }
        let w = canvas.width, h = canvas.height
        // Grid every 40 px, anchored on the canvas so it continues behind bezels.
        var x = 0
        while x < w { canvas.fill(Rect(x, 0, 1, h), theme.edge.faded(0.35)); x += 40 }
        var y = 0
        while y < h { canvas.fill(Rect(0, y, w, 1), theme.edge.faded(0.35)); y += 40 }
        // Diagonals: a step across a bezel shows a spacing error at a glance
        // (one pixel off sideways moves the line half a pixel up or down).
        let rise = 2
        var start = -h * rise
        while start < w {
            canvas.line(from: Point(start, h), to: Point(start + h * rise, 0), theme.accent, width: 2)
            start += 160
        }
        // One circle centred on the wall, the size of the shorter side.
        let r = Double(min(w, h)) / 2 - 6
        canvas.ring(center: Point(w / 2, h / 2), radius: r, thickness: 2, startDegrees: 0, endDegrees: 360, theme.accent2)
        // Horizontal rulers in the middle of each row of boards.
        for band in WallKit.rowBands(g) {
            canvas.fill(Rect(0, band.midY, w, 2), theme.ok)
        }
        // Readouts and keys on the glass.
        let order = g.boards.compactMap { g.screens[$0] }
        if let first = order.first {
            canvas.fillChamfered(Rect(first.x + 6, first.y + 6, 200, 40), cut: 6, theme.panel)
            canvas.text("SPACING", at: Point(first.x + 14, first.y + 10), font: fonts.tiny, theme.textDim)
            var text = String(format: "%+.1f MM", g.layout.spacingX)
            if g.layout.rows > 1 { text += String(format: "  Y %+.1f", g.layout.spacingY) }
            canvas.text(text, at: Point(first.x + 14, first.y + 22), font: fonts.heading, theme.text)
            if let a = g.boards.first, let b = g.boards.dropFirst().first, let gap = g.gap(from: a, to: b) {
                canvas.text(String(format: "GAP %d PX  %.1f MM", gap, Double(gap) * BoardOutline.millimetresPerPixel),
                            at: Point(first.x + 112, first.y + 10), font: fonts.tiny, theme.textDim)
            }
        }
        if let last = order.last {
            canvas.fillChamfered(Rect(last.maxX - 206, last.y + 6, 200, 40), cut: 6, theme.panel)
            canvas.paragraph("Make the lines run straight across the bezels.", in: Rect(last.maxX - 198, last.y + 10, 186, 34),
                             font: fonts.labelSmall, theme.text)
        }
        for key in keys() {
            HUD.button(canvas, context, key.rect, label: key.label, tone: key.label == "DONE" ? .ok : .accent,
                       pressed: pressed.map(key.rect.contains) ?? false)
        }
    }
}
