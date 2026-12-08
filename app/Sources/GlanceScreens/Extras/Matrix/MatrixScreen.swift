import Foundation
import GlanceCockpit
import GlanceCore

/// Digital rain that fits a 90 KB/s link.
///
/// The screen is a grid of glyph cells. Each cell has one of four
/// brightness levels and only changes when a drop's head enters it, leaves
/// it, or its trail ends, so a tick touches about three cells per falling
/// drop instead of the whole trail. Drops are sparse and slow-ish, and the
/// rest of the screen is flat background, which costs nothing.
///
/// The extra: a hidden line (the time and what the agents are doing) sits
/// across the middle row. Drops passing over it decode its letters, which
/// stay lit for a while, so the message slowly assembles out of the rain.
public final class MatrixScreen: Screen {
    public let id = "matrix"
    public let title = "MATRIX"
    public let framesPerSecond = 10

    static let cellW = 8, cellH = 12
    static let ticksPerSecond = 10.0
    /// Grid size in cells: 40 x 20 on a board, more across a wall.
    let cols: Int, rows: Int
    /// The row that hides the message.
    public var messageRow: Int
    /// Columns the message is laid out on, left to right. Nil: centred on
    /// the row. A wall passes only the columns on glass, so the letters
    /// skip the bezels.
    public var messageColumns: [Int]?
    static let decodedFor = 140  // ticks a decoded letter stays lit

    struct Drop {
        var head: Int  // row of the head; may be above or below the screen
        var period: Int  // ticks per row
        var length: Int
        var phase: Int
    }

    private var rng: XRandom
    private var drops: [Drop?]
    private var glyphs: [UInt8]  // index into `alphabet` per cell
    /// Level per cell: 0 empty, 1 dim trail, 2 trail, 3 head.
    private var level: [UInt8]
    private var decodedAt: [Int]  // per column of the message row, tick decoded (or -inf)
    private var tick = 0
    private let cockpit: CockpitStore?
    private let model = ClockModel()
    /// How many drops may fall at once; the main link-budget knob.
    public var maxDrops: Int

    static let alphabet: [Character] = Array("0123456789ABCDEFZ:.=*+-<>|$#@%&?!")

    /// - Parameters:
    ///   - columns, rows: grid size in 8x12 cells (a board is 40 x 20).
    public init(cockpit: CockpitStore?, seed: UInt64 = 1999, maxDrops: Int = 30,
                columns: Int = Display.width / 8, rows: Int = Display.height / 12) {
        self.cockpit = cockpit
        self.maxDrops = maxDrops
        cols = max(1, columns)
        self.rows = max(1, rows)
        messageRow = self.rows / 2
        rng = XRandom(seed: seed)
        let n = cols * self.rows
        drops = Array(repeating: nil, count: cols)
        glyphs = (0..<n).map { _ in 0 }
        level = Array(repeating: 0, count: n)
        decodedAt = Array(repeating: Int.min / 2, count: cols)
        for i in 0..<n { glyphs[i] = UInt8(rng.int(0..<MatrixScreen.alphabet.count)) }
        // Start mid-fall so the first frame already looks like rain.
        for _ in 0..<maxDrops { spawn(midway: true) }
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap = gesture else { return false }
        // A tap is a burst: a few extra drops right away.
        for _ in 0..<6 { spawn(midway: false, force: true) }
        return true
    }

    private func spawn(midway: Bool, force: Bool = false) {
        let active = drops.compactMap { $0 }.count
        guard force || active < maxDrops else { return }
        let free = drops.indices.filter { drops[$0] == nil }
        guard !free.isEmpty else { return }
        let col = free[rng.int(0..<free.count)]
        let length = 5 + rng.int(0..<10)
        let head = midway ? rng.int(0..<(rows + length)) : -rng.int(0..<4)
        drops[col] = Drop(head: head, period: 1 + rng.int(0..<3), length: length, phase: rng.int(0..<3))
        if midway { paint(col, drops[col]!) }
    }

    /// Writes a drop's whole trail at once (used when starting mid-fall).
    private func paint(_ col: Int, _ d: Drop) {
        for row in 0..<rows {
            let dist = d.head - row
            level[row * cols + col] = MatrixScreen.levelFor(distance: dist, length: d.length)
        }
    }

    static func levelFor(distance: Int, length: Int) -> UInt8 {
        if distance == 0 { return 3 }
        if distance > 0, distance < 4 { return 2 }
        if distance >= 4, distance < length { return 1 }
        return 0
    }

    private func step() {
        tick += 1
        for col in 0..<cols {
            guard var d = drops[col] else { continue }
            guard (tick + d.phase) % d.period == 0 else { continue }
            d.head += 1
            // Only the cells whose level changes are touched.
            for dist in [0, 1, 4, d.length] {
                let row = d.head - dist
                guard row >= 0, row < rows else { continue }
                let i = row * cols + col
                level[i] = MatrixScreen.levelFor(distance: dist, length: d.length)
                if dist == 0 {
                    glyphs[i] = UInt8(rng.int(0..<MatrixScreen.alphabet.count))
                    if row == messageRow { decodedAt[col] = tick }
                }
            }
            drops[col] = d.head - d.length >= rows ? nil : d
        }
        // A few trail glyphs flicker to a new symbol, as in the film.
        for _ in 0..<2 {
            let i = rng.int(0..<(cols * rows))
            if level[i] == 2 { glyphs[i] = UInt8(rng.int(0..<MatrixScreen.alphabet.count)) }
        }
        if rng.unit() < 0.7 { spawn(midway: false) }
    }

    /// The message hidden in the middle row.
    func message(_ context: RenderContext) -> String {
        var text = model.hoursMinutes(context.date)
        if let state = cockpit?.state {
            let s = AgentSummary(state)
            switch s.mood {
            case .needsYou: text += "  \(s.waiting) NEED\(s.waiting == 1 ? "S" : "") YOU"
            case .running: text += "  \(s.running) AGENT\(s.running == 1 ? "" : "S") AT WORK"
            case .idle: text += "  AGENTS IDLE"
            case .offline: text += "  WAKE UP"
            }
        } else {
            text += "  WAKE UP"
        }
        return text
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let target = Int((context.time * MatrixScreen.ticksPerSecond).rounded(.down))
        // Catch up in bounded steps; a long pause simply skips ahead.
        var steps = 0
        while tick < target, steps < 400 {
            step()
            steps += 1
        }
        if tick < target { tick = target }

        let theme = context.theme
        canvas.clear(theme.background)
        let font = context.fonts.small
        let colors: [Color] = [
            theme.background,
            theme.accent.mixed(with: theme.background, 0.62),
            theme.accent,
            theme.accent.mixed(with: .white, 0.75),
        ]
        let message = Array(message(context))
        // Which letter of the message sits in each column of its row.
        var letterAt: [Int: Character] = [:]
        if let slots = messageColumns {
            let start = max(0, (slots.count - message.count) / 2)
            for (k, ch) in message.enumerated() where start + k < slots.count { letterAt[slots[start + k]] = ch }
        } else {
            let pad = (cols - message.count) / 2
            for (k, ch) in message.enumerated() { letterAt[pad + k] = ch }
        }
        for row in 0..<rows {
            for col in 0..<cols {
                let i = row * cols + col
                let origin = Point(col * MatrixScreen.cellW, row * MatrixScreen.cellH)
                if row == messageRow, let ch = letterAt[col], tick - decodedAt[col] < MatrixScreen.decodedFor {
                    if ch != " " {
                        canvas.text(String(ch), at: Point(origin.x + 1, origin.y), font: font, theme.text)
                        continue
                    }
                }
                let l = Int(level[i])
                guard l > 0 else { continue }
                let glyph = MatrixGlyphs.shared.glyph(Int(glyphs[i]), font: font, color: colors[l])
                canvas.draw(glyph, at: origin)
            }
        }
    }
}

/// Mirrored glyph bitmaps, rendered once per colour: mirrored Latin reads
/// as alien code without needing a katakana font.
final class MatrixGlyphs: @unchecked Sendable {
    static let shared = MatrixGlyphs()
    private var cache: [String: Bitmap] = [:]
    private let lock = NSLock()

    func glyph(_ index: Int, font: Font, color: Color) -> Bitmap {
        let key = "\(index)-\(color.packed)-\(ObjectIdentifier(font).hashValue)"
        lock.lock()
        defer { lock.unlock() }
        if let b = cache[key] { return b }
        let canvas = Canvas(Bitmap(width: MatrixScreen.cellW, height: MatrixScreen.cellH, fill: .clear))
        canvas.text(String(MatrixScreen.alphabet[index]), at: Point(1, 0), font: font, color)
        let src = canvas.bitmap
        let out = Bitmap(width: src.width, height: src.height)
        for y in 0..<src.height {
            for x in 0..<src.width { out.pixels[y * src.width + x] = src.pixels[y * src.width + (src.width - 1 - x)] }
        }
        // Pixel fonts are 1-bit, so the mirrored glyph stays crisp and opaque.
        cache[key] = out
        return out
    }
}
