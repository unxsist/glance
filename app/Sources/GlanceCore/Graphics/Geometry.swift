import Foundation

/// 8-bit straight-alpha colour.
public struct Color: Equatable, Hashable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8
    public var a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    /// `Color(0x00E5FF)`; alpha is separate so literals read like CSS hex.
    public init(_ hex: UInt32, alpha: UInt8 = 255) {
        self.init(r: UInt8((hex >> 16) & 0xFF), g: UInt8((hex >> 8) & 0xFF), b: UInt8(hex & 0xFF), a: alpha)
    }

    public static let clear = Color(r: 0, g: 0, b: 0, a: 0)
    public static let black = Color(0x000000)
    public static let white = Color(0xFFFFFF)

    public func alpha(_ alpha: UInt8) -> Color {
        Color(r: r, g: g, b: b, a: alpha)
    }

    /// Scales the existing alpha by `factor` (0...1).
    public func faded(_ factor: Double) -> Color {
        Color(r: r, g: g, b: b, a: UInt8(max(0, min(255, (Double(a) * factor).rounded()))))
    }

    /// Linear mix towards `other`; `t` 0 gives self, 1 gives `other`.
    public func mixed(with other: Color, _ t: Double) -> Color {
        let t = max(0, min(1, t))
        func mix(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8((Double(x) + (Double(y) - Double(x)) * t).rounded()) }
        return Color(r: mix(r, other.r), g: mix(g, other.g), b: mix(b, other.b), a: mix(a, other.a))
    }

    /// What the board's panel stores: 5 bits red, 6 green, 5 blue.
    public var rgb565: UInt16 {
        (UInt16(r & 0xF8) << 8) | (UInt16(g & 0xFC) << 3) | UInt16(b >> 3)
    }

    /// Packed `0xRRGGBBAA`, the in-memory pixel format of `Bitmap`.
    @inlinable public var packed: UInt32 {
        (UInt32(r) << 24) | (UInt32(g) << 16) | (UInt32(b) << 8) | UInt32(a)
    }

    @inlinable public init(packed: UInt32) {
        self.init(r: UInt8(packed >> 24), g: UInt8((packed >> 16) & 0xFF), b: UInt8((packed >> 8) & 0xFF), a: UInt8(packed & 0xFF))
    }
}

public struct Point: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int

    public init(_ x: Int, _ y: Int) {
        self.x = x
        self.y = y
    }
}

public struct Rect: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int

    public init(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var maxX: Int { x + w }
    public var maxY: Int { y + h }
    public var midX: Int { x + w / 2 }
    public var midY: Int { y + h / 2 }
    public var isEmpty: Bool { w <= 0 || h <= 0 }

    public func contains(_ p: Point) -> Bool {
        p.x >= x && p.x < maxX && p.y >= y && p.y < maxY
    }

    /// Shrinks by `d` on every side (negative grows).
    public func inset(_ d: Int) -> Rect { inset(dx: d, dy: d) }

    public func inset(dx: Int, dy: Int) -> Rect {
        Rect(x + dx, y + dy, w - 2 * dx, h - 2 * dy)
    }

    public func offset(_ dx: Int, _ dy: Int) -> Rect {
        Rect(x + dx, y + dy, w, h)
    }

    public func intersection(_ other: Rect) -> Rect {
        let nx = max(x, other.x)
        let ny = max(y, other.y)
        let nw = min(maxX, other.maxX) - nx
        let nh = min(maxY, other.maxY) - ny
        return nw > 0 && nh > 0 ? Rect(nx, ny, nw, nh) : Rect(nx, ny, 0, 0)
    }

    public func union(_ other: Rect) -> Rect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let nx = min(x, other.x)
        let ny = min(y, other.y)
        return Rect(nx, ny, max(maxX, other.maxX) - nx, max(maxY, other.maxY) - ny)
    }

    /// Splits off `amount` pixels from the top; `self` keeps the rest.
    public mutating func sliceTop(_ amount: Int) -> Rect {
        let part = Rect(x, y, w, min(amount, h))
        y += part.h
        h -= part.h
        return part
    }

    public mutating func sliceBottom(_ amount: Int) -> Rect {
        let part = Rect(x, maxY - min(amount, h), w, min(amount, h))
        h -= part.h
        return part
    }

    public mutating func sliceLeft(_ amount: Int) -> Rect {
        let part = Rect(x, y, min(amount, w), h)
        x += part.w
        w -= part.w
        return part
    }

    public mutating func sliceRight(_ amount: Int) -> Rect {
        let part = Rect(maxX - min(amount, w), y, min(amount, w), h)
        w -= part.w
        return part
    }
}
