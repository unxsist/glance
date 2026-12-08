import Foundation

/// The physical board a wall is built from: its outline and where the
/// visible 320x240 area sits inside it, in panel pixels (one pixel is
/// `millimetresPerPixel` on the glass). The glass is not centred: the USB
/// side has the wider margin, so turning a board over changes the gap to
/// its neighbours. That is why a wall is described by how far apart the
/// boards' edges are, and the gap between the pictures is worked out here.
public struct BoardOutline: Equatable, Sendable {
    /// Outline size, in panel pixels.
    public var width: Double
    public var height: Double
    /// Top-left corner of the visible area inside the outline, the board
    /// the right way up (USB socket on the left), in panel pixels.
    public var screenX: Double
    public var screenY: Double

    public init(width: Double, height: Double, screenX: Double, screenY: Double) {
        self.width = width
        self.height = height
        self.screenX = screenX
        self.screenY = screenY
    }

    /// The ESP32-2432S024: a 2.4" 320x240 panel (48.96 x 36.72 mm of active
    /// glass) on a 73 x 43.5 mm board, measured from the bezel picture the
    /// studio and simulator draw (`app/Support/bezel.json` at half size).
    public static let esp32_2432S024 = BoardOutline(width: 478.5, height: 284.5, screenX: 85.5, screenY: 22)

    /// Size of one panel pixel on the glass.
    public static let millimetresPerPixel = 48.96 / Double(Display.width)

    /// Margins around the visible area: left, right, top, bottom; turned
    /// 180 degrees when `flipped`.
    public func margins(flipped: Bool) -> (left: Double, right: Double, top: Double, bottom: Double) {
        let left = screenX, right = width - screenX - Double(Display.width)
        let top = screenY, bottom = height - screenY - Double(Display.height)
        return flipped ? (right, left, bottom, top) : (left, right, top, bottom)
    }
}

/// Which boards form a wall and how they sit, as a person describes it:
/// rows from the top, boards from the left, each the right way up or
/// turned over, and how far apart their edges are.
public struct WallLayout: Equatable, Sendable {
    public struct Slot: Equatable, Sendable {
        public var board: String
        public var column: Int
        public var row: Int
        /// Turned 180 degrees (USB socket on the right).
        public var flipped: Bool

        public init(board: String, column: Int, row: Int, flipped: Bool = false) {
            self.board = board
            self.column = column
            self.row = row
            self.flipped = flipped
        }
    }

    public var slots: [Slot]
    /// Millimetres between the edges of neighbouring boards: 0 when they
    /// touch. May be negative to correct an outline that is a little off.
    public var spacingX: Double
    public var spacingY: Double

    public init(slots: [Slot], spacingX: Double = 0, spacingY: Double = 0) {
        self.slots = slots
        self.spacingX = spacingX
        self.spacingY = spacingY
    }

    /// Rows of board ids (nil for an empty place), e.g. `[["a", "b", "c"]]`.
    public init(rows: [[String?]], flipped: Set<String> = [], spacingX: Double = 0, spacingY: Double = 0) {
        var slots: [Slot] = []
        for (r, row) in rows.enumerated() {
            for (c, id) in row.enumerated() {
                guard let id, !id.isEmpty, !slots.contains(where: { $0.board == id }) else { continue }
                slots.append(Slot(board: id, column: c, row: r, flipped: flipped.contains(id)))
            }
        }
        self.init(slots: slots, spacingX: spacingX, spacingY: spacingY)
    }

    public var columns: Int { (slots.map(\.column).max() ?? -1) + 1 }
    public var rows: Int { (slots.map(\.row).max() ?? -1) + 1 }

    /// Board ids in reading order: top row first, left to right.
    public var readingOrder: [String] {
        slots.sorted { ($0.row, $0.column) < ($1.row, $1.column) }.map(\.board)
    }

    /// The rows of board ids, with nil where a place is empty.
    public var grid: [[String?]] {
        var out = Array(repeating: Array(repeating: String?.none, count: columns), count: rows)
        for s in slots { out[s.row][s.column] = s.board }
        return out
    }
}

/// Where every board's picture sits on one canvas that covers the whole
/// wall. The canvas includes what lies behind the bezels, so a line that
/// crosses from one board to the next continues where it physically
/// should; the part behind a bezel is simply never sent.
public struct WallGeometry: Equatable, Sendable {
    public let layout: WallLayout
    public let outline: BoardOutline
    /// The wall canvas, in panel pixels.
    public let width: Int
    public let height: Int
    /// Each board's visible area on the canvas, by board id.
    public let screens: [String: Rect]
    /// Each board's outline on the canvas (fractional; may start left of
    /// or above the canvas, which begins at the first visible pixel).
    public let outlines: [String: (x: Double, y: Double)]

    public static func == (a: WallGeometry, b: WallGeometry) -> Bool {
        a.layout == b.layout && a.outline == b.outline
    }

    public init(_ layout: WallLayout, outline: BoardOutline = .esp32_2432S024) {
        self.layout = layout
        self.outline = outline
        let perMM = 1 / BoardOutline.millimetresPerPixel
        let pitchX = outline.width + layout.spacingX * perMM
        let pitchY = outline.height + layout.spacingY * perMM
        var raw: [String: (sx: Double, sy: Double, ox: Double, oy: Double)] = [:]
        for s in layout.slots {
            let ox = Double(s.column) * pitchX, oy = Double(s.row) * pitchY
            let m = outline.margins(flipped: s.flipped)
            raw[s.board] = (ox + m.left, oy + m.top, ox, oy)
        }
        let minX = raw.values.map(\.sx).min() ?? 0
        let minY = raw.values.map(\.sy).min() ?? 0
        var screens: [String: Rect] = [:]
        var outlines: [String: (x: Double, y: Double)] = [:]
        for (id, r) in raw {
            screens[id] = Rect(Int((r.sx - minX).rounded()), Int((r.sy - minY).rounded()), Display.width, Display.height)
            outlines[id] = (r.ox - minX, r.oy - minY)
        }
        self.screens = screens
        self.outlines = outlines
        width = screens.values.map(\.maxX).max() ?? Display.width
        height = screens.values.map(\.maxY).max() ?? Display.height
    }

    public var size: (w: Int, h: Int) { (width, height) }

    /// Boards in reading order.
    public var boards: [String] { layout.readingOrder }

    public func contains(_ board: String) -> Bool { screens[board] != nil }

    public func slot(_ board: String) -> WallLayout.Slot? { layout.slots.first { $0.board == board } }

    /// The board's part of a wall-sized picture, with its photo regions
    /// carried over so photographs still travel as JPEG.
    public func cut(_ wall: Bitmap, for board: String) -> Bitmap? {
        guard let r = screens[board] else { return nil }
        return WallGeometry.crop(wall, r)
    }

    /// `rect` of `bitmap` (any part outside it black), photo regions included.
    public static func crop(_ bitmap: Bitmap, _ r: Rect) -> Bitmap {
        let out: Bitmap
        if bitmap.bounds.intersection(r) == r {
            out = bitmap.cropped(r)
        } else {
            out = Bitmap(width: r.w, height: r.h, fill: .black)
            let inside = bitmap.bounds.intersection(r)
            if !inside.isEmpty {
                let part = bitmap.cropped(inside)
                Canvas(out).draw(part, at: Point(inside.x - r.x, inside.y - r.y))
            }
        }
        out.photoRegions = bitmap.photoRegions.compactMap { p in
            let i = p.intersection(r)
            return i.isEmpty ? nil : i.offset(-r.x, -r.y)
        }
        return out
    }

    /// A point on a board's screen as a point on the wall canvas.
    public func toWall(_ board: String, _ p: Point) -> Point? {
        guard let r = screens[board] else { return nil }
        return Point(r.x + p.x, r.y + p.y)
    }

    /// The board whose visible area holds a wall point, and the point on it.
    /// Nil behind a bezel.
    public func toBoard(_ p: Point) -> (board: String, point: Point)? {
        for id in boards {
            if let r = screens[id], r.contains(p) { return (id, Point(p.x - r.x, p.y - r.y)) }
        }
        return nil
    }

    /// Horizontal gap between two side-by-side pictures, in panel pixels
    /// (nil unless `b` is right of `a` in the same row).
    public func gap(from a: String, to b: String) -> Int? {
        guard let ra = screens[a], let rb = screens[b], let sa = slot(a), let sb = slot(b) else { return nil }
        if sa.row == sb.row, sb.column > sa.column { return rb.x - ra.maxX }
        if sa.column == sb.column, sb.row > sa.row { return rb.y - ra.maxY }
        return nil
    }

    /// The other boards, nearest first (by the distance between the
    /// centres of their pictures; ties go to the same row, then the right).
    public func neighbours(of board: String) -> [String] {
        guard let r = screens[board] else { return [] }
        let row = slot(board)?.row
        return boards.filter { $0 != board }.sorted { a, b in
            let ra = screens[a]!, rb = screens[b]!
            let da = hypot(Double(ra.midX - r.midX), Double(ra.midY - r.midY))
            let db = hypot(Double(rb.midX - r.midX), Double(rb.midY - r.midY))
            if abs(da - db) > 1 { return da < db }
            let sa = slot(a)?.row == row, sb = slot(b)?.row == row
            if sa != sb { return sa }
            return ra.x > rb.x
        }
    }

    /// The visible areas as columns of canvas x (for laying text out so it
    /// skips the bezels): the canvas x of each visible column, left to right.
    public func visibleColumns(row y: Int) -> [Int] {
        boards.compactMap { screens[$0] }.filter { $0.y <= y && y < $0.maxY }.sorted { $0.x < $1.x }.flatMap { $0.x..<$0.maxX }
    }
}
