import Foundation
import GlanceCore

/// Small drawing and formatting helpers shared by the extra pages (clock,
/// vitals, burn and the rest). Chrome still comes from `HUD`; these only
/// cover data graphics and number layout the kit does not have.
enum XKit {
    /// Draws `text` with every digit in a slot as wide as the font's widest
    /// digit, so a ticking clock or countdown never shifts sideways.
    /// `point.y` is the top of the line box; `align` anchors on `point.x`.
    /// - Returns: the width drawn.
    @discardableResult
    static func digits(
        _ canvas: Canvas, _ text: String, at point: Point, font: Font, _ color: Color, align: TextAlign = .center
    ) -> Int {
        let slot = digitSlot(font)
        let width = digitsWidth(text, font: font)
        var x: Int
        switch align {
        case .left: x = point.x
        case .center: x = point.x - width / 2
        case .right: x = point.x - width
        }
        for ch in text {
            let s = String(ch)
            if ch.isNumber {
                let w = font.width(of: s)
                canvas.text(s, at: Point(x + (slot - w) / 2, point.y), font: font, color)
                x += slot
            } else {
                canvas.text(s, at: Point(x, point.y), font: font, color)
                x += font.width(of: s)
            }
        }
        return width
    }

    static func digitsWidth(_ text: String, font: Font) -> Int {
        let slot = digitSlot(font)
        return text.reduce(0) { $0 + ($1.isNumber ? slot : font.width(of: String($1))) }
    }

    static func digitSlot(_ font: Font) -> Int {
        "0123456789".unicodeScalars.map { font.glyph(for: $0).advance }.max() ?? 0
    }

    /// The pixel rows a font's digits actually cover inside its line box,
    /// for centring big numerals optically rather than by line height.
    static func digitInk(_ font: Font) -> (top: Int, height: Int) {
        let g = font.glyph(for: "0")
        return (font.ascent - g.yOffset - g.height, g.height)
    }

    /// Tick marks around a circle: `count` marks, every `major`th longer.
    static func ticks(
        _ canvas: Canvas, center: Point, radius: Double, count: Int, length: Double, major: Int = 0,
        majorLength: Double? = nil, _ color: Color, majorColor: Color? = nil
    ) {
        for i in 0..<count {
            let isMajor = major > 0 && i % major == 0
            let len = isMajor ? (majorLength ?? length * 2) : length
            let a = Double(i) / Double(count) * 2 * .pi
            let s = sin(a), c = -cos(a)
            let p0 = Point(center.x + Int((radius * s).rounded()), center.y + Int((radius * c).rounded()))
            let p1 = Point(center.x + Int(((radius - len) * s).rounded()), center.y + Int(((radius - len) * c).rounded()))
            canvas.line(from: p0, to: p1, isMajor ? (majorColor ?? color) : color, width: 1)
        }
    }

    /// Point on a circle, clockwise from 12 o'clock.
    static func polar(_ center: Point, _ radius: Double, degrees: Double) -> Point {
        let a = degrees * .pi / 180
        return Point(center.x + Int((radius * sin(a)).rounded()), center.y - Int((radius * cos(a)).rounded()))
    }

    /// Vertical bar chart, oldest on the left. Bars are flat colour with a
    /// brighter cap, which costs little on the wire.
    static func bars(
        _ canvas: Canvas, _ rect: Rect, values: [Double], maxValue: Double, _ color: Color, cap: Color, gap: Int = 1
    ) {
        guard !values.isEmpty, rect.w > 0, rect.h > 0 else { return }
        let top = max(maxValue, 0.000_001)
        for (i, v) in values.enumerated() {
            let x0 = rect.x + i * rect.w / values.count
            let x1 = rect.x + (i + 1) * rect.w / values.count - gap
            let h = Int((max(0, min(1, v / top)) * Double(rect.h)).rounded())
            guard h > 0, x1 > x0 else { continue }
            canvas.fill(Rect(x0, rect.maxY - h, x1 - x0, h), color)
            canvas.fill(Rect(x0, rect.maxY - h, x1 - x0, 1), cap)
        }
    }

    /// Horizontal dashed guide line.
    static func dashes(_ canvas: Canvas, y: Int, from x0: Int, to x1: Int, _ color: Color, on: Int = 2, off: Int = 3) {
        var x = x0
        while x < x1 {
            canvas.fill(Rect(x, y, min(on, x1 - x), 1), color)
            x += on + off
        }
    }

    /// Bright corner ticks around a rect, the HUD "target" bracket.
    static func brackets(_ canvas: Canvas, _ r: Rect, _ color: Color, length: Int = 6) {
        canvas.fill(Rect(r.x, r.y, length, 1), color)
        canvas.fill(Rect(r.x, r.y, 1, length), color)
        canvas.fill(Rect(r.maxX - length, r.y, length, 1), color)
        canvas.fill(Rect(r.maxX - 1, r.y, 1, length), color)
        canvas.fill(Rect(r.x, r.maxY - 1, length, 1), color)
        canvas.fill(Rect(r.x, r.maxY - length, 1, length), color)
        canvas.fill(Rect(r.maxX - length, r.maxY - 1, length, 1), color)
        canvas.fill(Rect(r.maxX - 1, r.maxY - length, 1, length), color)
    }
}

/// Compact text for durations, sizes and rates.
public enum XFormat {
    /// `42s`, `7m`, `3h 12m`, `5d 4h`.
    public static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        switch s {
        case ..<60: return "\(s)s"
        case ..<3600: return "\(s / 60)m"
        case ..<86_400: return s % 3600 / 60 == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(s % 3600 / 60)m"
        default: return s % 86_400 / 3600 == 0 ? "\(s / 86_400)d" : "\(s / 86_400)d \(s % 86_400 / 3600)h"
        }
    }

    /// Binary byte sizes: `512B`, `3.4K`, `12M`, `7.8G`, `1.2T`.
    public static func bytes(_ value: Double) -> String {
        let units = ["B", "K", "M", "G", "T", "P"]
        var v = max(0, value)
        var i = 0
        while v >= 1000, i < units.count - 1 {
            v /= 1024
            i += 1
        }
        if i == 0 { return "\(Int(v.rounded()))B" }
        return (v < 10 ? String(format: "%.1f", v) : String(Int(v.rounded()))) + units[i]
    }

    /// `mm:ss`, or `h:mm:ss` from an hour up.
    public static func countdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.up)))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// Where pages remember small choices (the clock face, the timer length)
/// between launches.
public protocol PageSettings: AnyObject {
    func integer(_ key: String) -> Int?
    func set(_ value: Int, for key: String)
}

/// Settings kept in memory only: tests, the simulator, previews.
public final class MemoryPageSettings: PageSettings {
    private var values: [String: Int] = [:]
    private let lock = NSLock()

    public init(_ values: [String: Int] = [:]) { self.values = values }

    public func integer(_ key: String) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func set(_ value: Int, for key: String) {
        lock.lock()
        values[key] = value
        lock.unlock()
    }
}

/// Settings in `UserDefaults` under `glance.page.<key>`, so they survive a
/// restart of the app.
public final class DefaultsPageSettings: PageSettings {
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func integer(_ key: String) -> Int? {
        defaults.object(forKey: "glance.page." + key) == nil ? nil : defaults.integer(forKey: "glance.page." + key)
    }

    public func set(_ value: Int, for key: String) {
        defaults.set(value, forKey: "glance.page." + key)
    }
}

/// Fixed-size history of samples, oldest first, for sparklines.
struct History {
    let capacity: Int
    private(set) var values: [Double] = []

    init(capacity: Int) { self.capacity = capacity }

    mutating func append(_ v: Double) {
        values.append(v)
        if values.count > capacity { values.removeFirst(values.count - capacity) }
    }

    /// Left-padded with zeros to `capacity`, so a chart fills from the right.
    var padded: [Double] { Array(repeating: 0, count: capacity - values.count) + values }
    var last: Double { values.last ?? 0 }
    var max: Double { values.max() ?? 0 }
}

/// Small deterministic random generator so animations and seeds are
/// reproducible in the simulator and in tests.
struct XRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
