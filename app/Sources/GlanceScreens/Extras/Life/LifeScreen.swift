import Foundation
import GlanceCore

/// Conway's Game of Life on a torus. Each live cell remembers its age so
/// the page can colour newborns hot and old structures cool.
public struct LifeGrid: Equatable {
    public let width: Int
    public let height: Int
    /// 0 = dead, otherwise age in generations + 1 (capped at 255).
    public private(set) var cells: [UInt8]
    public private(set) var generation = 0

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        cells = Array(repeating: 0, count: width * height)
    }

    /// A grid from rows of text: `#` or `O` alive, anything else dead.
    public init(_ rows: [String]) {
        let w = rows.map(\.count).max() ?? 0
        self.init(width: w, height: rows.count)
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() where ch == "#" || ch == "O" { cells[y * w + x] = 1 }
        }
    }

    public func isAlive(_ x: Int, _ y: Int) -> Bool {
        cells[((y % height + height) % height) * width + (x % width + width) % width] != 0
    }

    public func age(_ x: Int, _ y: Int) -> Int { max(0, Int(cells[y * width + x]) - 1) }

    public mutating func set(_ x: Int, _ y: Int, alive: Bool) {
        cells[((y % height + height) % height) * width + (x % width + width) % width] = alive ? 1 : 0
    }

    public var population: Int { cells.reduce(0) { $0 + ($1 != 0 ? 1 : 0) } }

    /// One generation (B3/S23). Returns how many cells were born and died.
    @discardableResult
    public mutating func step() -> (born: Int, died: Int) {
        var next = cells
        var born = 0, died = 0
        for y in 0..<height {
            let up = ((y - 1 + height) % height) * width, row = y * width, down = ((y + 1) % height) * width
            for x in 0..<width {
                let l = (x - 1 + width) % width, r = (x + 1) % width
                var n = 0
                if cells[up + l] != 0 { n += 1 }
                if cells[up + x] != 0 { n += 1 }
                if cells[up + r] != 0 { n += 1 }
                if cells[row + l] != 0 { n += 1 }
                if cells[row + r] != 0 { n += 1 }
                if cells[down + l] != 0 { n += 1 }
                if cells[down + x] != 0 { n += 1 }
                if cells[down + r] != 0 { n += 1 }
                let c = cells[row + x]
                if c != 0 {
                    if n == 2 || n == 3 {
                        next[row + x] = c == 255 ? 255 : c + 1
                    } else {
                        next[row + x] = 0
                        died += 1
                    }
                } else if n == 3 {
                    next[row + x] = 1
                    born += 1
                }
            }
        }
        cells = next
        generation += 1
        return (born, died)
    }

    /// Hash of which cells are alive (ages ignored), for spotting cycles.
    public var shapeHash: UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for (i, c) in cells.enumerated() where c != 0 {
            h ^= UInt64(i)
            h = h &* 0x0000_0100_0000_01B3
        }
        return h
    }

    /// Fills about `density` of the cells at random.
    mutating func randomize(density: Double, rng: inout XRandom) {
        for i in cells.indices { cells[i] = rng.unit() < density ? 1 : 0 }
        generation = 0
    }

    /// Clears the grid and stamps `pattern` centred.
    mutating func stamp(_ pattern: [String], rng: inout XRandom) {
        cells = Array(repeating: 0, count: width * height)
        let ph = pattern.count, pw = pattern.map(\.count).max() ?? 0
        let ox = (width - pw) / 2 + rng.int(-4..<5), oy = (height - ph) / 2 + rng.int(-3..<4)
        for (y, row) in pattern.enumerated() {
            for (x, ch) in row.enumerated() where ch == "#" || ch == "O" { set(ox + x, oy + y, alive: true) }
        }
        generation = 0
    }
}

/// Watches a run of generations and says when it has stopped being
/// interesting: extinct, frozen or cycling (any period up to `window`), or
/// with a population that has barely moved for a long time (gliders
/// circling a torus never repeat exactly, but they never change either).
public struct StagnationDetector {
    public var window = 48
    public var flatGenerations = 150
    public var flatRange = 6
    private var hashes: [UInt64] = []
    private var populations: [Int] = []

    public init() {}

    public mutating func reset() {
        hashes.removeAll()
        populations.removeAll()
    }

    /// Feeds the grid after a step; true when it is time to reseed.
    public mutating func isStagnant(_ grid: LifeGrid) -> Bool {
        let pop = grid.population
        if pop == 0 { return true }
        let h = grid.shapeHash
        let repeated = hashes.contains(h)
        hashes.append(h)
        if hashes.count > window { hashes.removeFirst() }
        populations.append(pop)
        if populations.count > flatGenerations { populations.removeFirst() }
        if repeated { return true }
        if populations.count == flatGenerations, let lo = populations.min(), let hi = populations.max(), hi - lo <= flatRange {
            return true
        }
        return false
    }
}

/// Game of Life with neon cells coloured by age. Tap to reseed; it reseeds
/// itself a few seconds after the board settles into still life, cycles or
/// lonely gliders.
public final class LifeScreen: Screen {
    public let id = "life"
    public let title = "LIFE"
    public let framesPerSecond = 6

    static let cell = 5
    public private(set) var grid = LifeGrid(width: Display.width / LifeScreen.cell, height: Display.height / LifeScreen.cell)
    private var detector = StagnationDetector()
    private var rng: XRandom
    private var lastStep = -Double.infinity
    /// Generations left to show after stagnation before reseeding.
    private var countdown: Int?
    public private(set) var seeds = 0
    public var generationsPerSecond = 6.0

    static let patterns: [(name: String, rows: [String])] = [
        ("R-PENTOMINO", [".##", "##.", ".#."]),
        ("ACORN", [".#.....", "...#...", "##..###"]),
        ("DIEHARD", ["......#.", "##......", ".#...###"]),
        ("GOSPER GUN", [
            "........................#...........",
            "......................#.#...........",
            "............##......##............##",
            "...........#...#....##............##",
            "##........#.....#...##..............",
            "##........#...#.##....#.#...........",
            "..........#.....#.......#...........",
            "...........#...#....................",
            "............##......................",
        ]),
    ]
    public private(set) var seedName = "RANDOM"

    public init(seed: UInt64 = 42) {
        rng = XRandom(seed: seed)
        reseed(pattern: false)
    }

    /// Runs `generations` ahead without drawing (previews, the simulator).
    public func warmUp(_ generations: Int) {
        for _ in 0..<generations { advance() }
    }

    public func handle(_ gesture: Gesture, _ context: RenderContext) -> Bool {
        guard case .tap = gesture else { return false }
        reseed()
        return true
    }

    /// Mostly random soups; one time in four a famous pattern.
    public func reseed(pattern: Bool? = nil) {
        seeds += 1
        if pattern ?? (rng.unit() < 0.25) {
            let p = LifeScreen.patterns[rng.int(0..<LifeScreen.patterns.count)]
            grid.stamp(p.rows, rng: &rng)
            seedName = p.name
        } else {
            grid.randomize(density: 0.18 + 0.14 * rng.unit(), rng: &rng)
            seedName = "SOUP"
        }
        detector.reset()
        countdown = nil
    }

    func advance() {
        grid.step()
        if let c = countdown {
            if c <= 0 { reseed() } else { countdown = c - 1 }
        } else if detector.isStagnant(grid) {
            countdown = Int(generationsPerSecond * 3)
        }
    }

    public func draw(_ canvas: Canvas, _ context: RenderContext) {
        let interval = 1 / generationsPerSecond
        if context.time < lastStep { lastStep = context.time }
        var steps = 0
        while context.time - lastStep >= interval, steps < 40 {
            if lastStep == -Double.infinity { lastStep = context.time; break }
            advance()
            lastStep += interval
            steps += 1
        }
        if context.time - lastStep >= interval { lastStep = context.time }

        let theme = context.theme
        canvas.clear(theme.background)
        // Ages fall into four bands, so a cell's colour changes only a few
        // times in its life and steady structures cost nothing to resend.
        let hot = theme.accent2.mixed(with: .white, 0.55)
        let young = theme.accent2
        let adult = theme.accent
        let old = theme.accent.mixed(with: theme.background, 0.55)
        let c = LifeScreen.cell
        for y in 0..<grid.height {
            for x in 0..<grid.width {
                let v = grid.cells[y * grid.width + x]
                guard v != 0 else { continue }
                let color: Color
                switch v {
                case 1: color = hot
                case 2...4: color = young
                case 5...30: color = adult
                default: color = old
                }
                canvas.fill(Rect(x * c, y * c, c - 1, c - 1), color)
            }
        }

        // Status tag, top left: generation, population, and the reseed countdown.
        let font = context.fonts.tiny
        var text = "GEN \(grid.generation)  POP \(grid.population)"
        if countdown != nil { text += "  STABLE  RESEEDING" } else if grid.generation < 40 { text += "  " + seedName }
        let w = font.width(of: text) + 8
        canvas.fillChamfered(Rect(2, 2, w, 12), cut: 3, theme.background.alpha(220), corners: [.bottomRight])
        canvas.strokeChamfered(Rect(2, 2, w, 12), cut: 3, theme.edge, corners: [.bottomRight])
        canvas.text(text, at: Point(6, 4), font: font, countdown != nil ? theme.warn : theme.textDim)
    }
}
