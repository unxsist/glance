import Foundation

/// An RGBA image in memory. Both the drawing target of `Canvas` and the type
/// of every loaded asset. Pixels are packed `0xRRGGBBAA`, straight alpha.
public final class Bitmap: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt32]
    /// Areas that hold photographs or video, which the link to a board may
    /// send with lossy (JPEG) coding; everything else stays pixel-exact
    /// unless it looks photographic by itself. Set with `Canvas.markPhoto`.
    public var photoRegions: [Rect] = []

    public init(width: Int, height: Int, fill: Color = .clear) {
        self.width = max(0, width)
        self.height = max(0, height)
        self.pixels = [UInt32](repeating: fill.packed, count: self.width * self.height)
    }

    public init(width: Int, height: Int, pixels: [UInt32]) {
        precondition(pixels.count == width * height, "pixel count does not match size")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public var bounds: Rect { Rect(0, 0, width, height) }

    @inlinable public subscript(x: Int, y: Int) -> Color {
        get { Color(packed: pixels[y * width + x]) }
        set { pixels[y * width + x] = newValue.packed }
    }

    public func copy() -> Bitmap {
        let b = Bitmap(width: width, height: height, pixels: pixels)
        b.photoRegions = photoRegions
        return b
    }

    public func cropped(_ rect: Rect) -> Bitmap {
        let r = rect.intersection(bounds)
        let out = Bitmap(width: r.w, height: r.h)
        for row in 0..<r.h {
            let src = (r.y + row) * width + r.x
            out.pixels.replaceSubrange(row * r.w..<(row + 1) * r.w, with: pixels[src..<src + r.w])
        }
        return out
    }

    /// Resamples to a new size. Shrinking averages the covered source pixels
    /// (so downscaled art stays smooth); growing uses nearest neighbour (so
    /// pixel art stays crisp).
    public func scaled(width newWidth: Int, height newHeight: Int) -> Bitmap {
        let out = Bitmap(width: newWidth, height: newHeight)
        guard width > 0, height > 0, newWidth > 0, newHeight > 0 else { return out }
        for oy in 0..<newHeight {
            let y0 = oy * height / newHeight
            let y1 = max(y0 + 1, (oy + 1) * height / newHeight)
            for ox in 0..<newWidth {
                let x0 = ox * width / newWidth
                let x1 = max(x0 + 1, (ox + 1) * width / newWidth)
                var r = 0, g = 0, b = 0, a = 0
                for sy in y0..<min(y1, height) {
                    for sx in x0..<min(x1, width) {
                        let p = pixels[sy * width + sx]
                        let pa = Int(p & 0xFF)
                        // Weight colour by alpha so transparent pixels do not darken edges.
                        r += Int(p >> 24) * pa
                        g += Int((p >> 16) & 0xFF) * pa
                        b += Int((p >> 8) & 0xFF) * pa
                        a += pa
                    }
                }
                let n = (min(y1, height) - y0) * (min(x1, width) - x0)
                if a > 0 {
                    out.pixels[oy * newWidth + ox] = Color(
                        r: UInt8(r / a), g: UInt8(g / a), b: UInt8(b / a), a: UInt8(a / max(1, n))
                    ).packed
                }
            }
        }
        return out
    }

    /// Box blur on all four channels, used to build glows. Three passes of a
    /// box blur are a close stand-in for a Gaussian.
    public func blurred(radius: Int, passes: Int = 2) -> Bitmap {
        guard radius > 0, width > 0, height > 0 else { return copy() }
        var src = premultipliedChannels()
        var dst = src
        for _ in 0..<passes {
            boxBlur(&src, &dst, horizontal: true, radius: radius)
            boxBlur(&dst, &src, horizontal: false, radius: radius)
        }
        let out = Bitmap(width: width, height: height)
        for i in 0..<width * height {
            let a = src[i * 4 + 3]
            guard a > 0 else { continue }
            func un(_ v: Int) -> UInt8 { UInt8(min(255, v * 255 / a)) }
            out.pixels[i] = Color(r: un(src[i * 4]), g: un(src[i * 4 + 1]), b: un(src[i * 4 + 2]), a: UInt8(min(255, a))).packed
        }
        return out
    }

    private func premultipliedChannels() -> [Int] {
        var out = [Int](repeating: 0, count: width * height * 4)
        for i in 0..<width * height {
            let p = pixels[i]
            let a = Int(p & 0xFF)
            out[i * 4] = Int(p >> 24) * a / 255
            out[i * 4 + 1] = Int((p >> 16) & 0xFF) * a / 255
            out[i * 4 + 2] = Int((p >> 8) & 0xFF) * a / 255
            out[i * 4 + 3] = a
        }
        return out
    }

    private func boxBlur(_ src: inout [Int], _ dst: inout [Int], horizontal: Bool, radius: Int) {
        let lines = horizontal ? height : width
        let length = horizontal ? width : height
        let window = radius * 2 + 1
        for line in 0..<lines {
            for channel in 0..<4 {
                var sum = 0
                func index(_ i: Int) -> Int {
                    let c = max(0, min(length - 1, i))
                    return (horizontal ? line * width + c : c * width + line) * 4 + channel
                }
                for i in -radius...radius { sum += src[index(i)] }
                for i in 0..<length {
                    dst[index(i)] = sum / window
                    sum += src[index(i + radius + 1)] - src[index(i - radius)]
                }
            }
        }
    }
}

// MARK: - QOI (https://qoiformat.org), the on-disk format for image assets.
// Lossless, no dependencies, and small enough to read in one screen of code.

public enum QOIError: Error {
    case notQOI
    case truncated
}

extension Bitmap {
    public convenience init(qoi data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 22, bytes[0] == 0x71, bytes[1] == 0x6F, bytes[2] == 0x69, bytes[3] == 0x66 else {
            throw QOIError.notQOI
        }
        func be32(_ i: Int) -> Int {
            Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
        }
        let w = be32(4), h = be32(8)
        // Each side first: two 32-bit sides multiplied overflow and trap.
        guard w > 0, h > 0, w <= 1 << 16, h <= 1 << 16, w * h <= 16_000_000 else { throw QOIError.notQOI }

        var out = [UInt32](repeating: 0, count: w * h)
        var index = [UInt32](repeating: 0, count: 64)
        var r: UInt8 = 0, g: UInt8 = 0, b: UInt8 = 0, a: UInt8 = 255
        var pos = 14
        var run = 0
        let end = bytes.count - 8
        for i in 0..<w * h {
            if run > 0 {
                run -= 1
            } else {
                guard pos < end else { throw QOIError.truncated }
                let tag = bytes[pos]
                pos += 1
                if tag == 0xFE {
                    guard pos + 3 <= end else { throw QOIError.truncated }
                    r = bytes[pos]; g = bytes[pos + 1]; b = bytes[pos + 2]
                    pos += 3
                } else if tag == 0xFF {
                    guard pos + 4 <= end else { throw QOIError.truncated }
                    r = bytes[pos]; g = bytes[pos + 1]; b = bytes[pos + 2]; a = bytes[pos + 3]
                    pos += 4
                } else if tag & 0xC0 == 0x00 {
                    let p = index[Int(tag)]
                    r = UInt8(p >> 24); g = UInt8((p >> 16) & 0xFF); b = UInt8((p >> 8) & 0xFF); a = UInt8(p & 0xFF)
                } else if tag & 0xC0 == 0x40 {
                    r = r &+ ((tag >> 4) & 0x03) &- 2
                    g = g &+ ((tag >> 2) & 0x03) &- 2
                    b = b &+ (tag & 0x03) &- 2
                } else if tag & 0xC0 == 0x80 {
                    guard pos < end else { throw QOIError.truncated }
                    let second = bytes[pos]
                    pos += 1
                    let dg = (tag & 0x3F) &- 32
                    r = r &+ dg &- 8 &+ ((second >> 4) & 0x0F)
                    g = g &+ dg
                    b = b &+ dg &- 8 &+ (second & 0x0F)
                } else {
                    run = Int(tag & 0x3F)
                }
                index[(Int(r) * 3 + Int(g) * 5 + Int(b) * 7 + Int(a) * 11) % 64] =
                    UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | UInt32(a)
            }
            out[i] = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | UInt32(a)
        }
        self.init(width: w, height: h, pixels: out)
    }

    public func qoiData() -> Data {
        var out = [UInt8]()
        out.reserveCapacity(width * height * 2 + 22)
        out += [0x71, 0x6F, 0x69, 0x66]
        for value in [width, height] {
            out += [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
        }
        out += [4, 0]

        var index = [UInt32](repeating: 0, count: 64)
        var previous: UInt32 = 0x0000_00FF
        var run = 0
        for (i, pixel) in pixels.enumerated() {
            if pixel == previous {
                run += 1
                if run == 62 || i == pixels.count - 1 {
                    out.append(0xC0 | UInt8(run - 1))
                    run = 0
                }
                continue
            }
            if run > 0 {
                out.append(0xC0 | UInt8(run - 1))
                run = 0
            }
            let r = UInt8(pixel >> 24), g = UInt8((pixel >> 16) & 0xFF), b = UInt8((pixel >> 8) & 0xFF), a = UInt8(pixel & 0xFF)
            let slot = (Int(r) * 3 + Int(g) * 5 + Int(b) * 7 + Int(a) * 11) % 64
            if index[slot] == pixel {
                out.append(UInt8(slot))
            } else {
                index[slot] = pixel
                let pr = UInt8(previous >> 24), pg = UInt8((previous >> 16) & 0xFF), pb = UInt8((previous >> 8) & 0xFF)
                if a == UInt8(previous & 0xFF) {
                    let dr = Int8(bitPattern: r &- pr), dg = Int8(bitPattern: g &- pg), db = Int8(bitPattern: b &- pb)
                    let drg = dr &- dg, dbg = db &- dg
                    if dr >= -2, dr <= 1, dg >= -2, dg <= 1, db >= -2, db <= 1 {
                        out.append(0x40 | UInt8(dr + 2) << 4 | UInt8(dg + 2) << 2 | UInt8(db + 2))
                    } else if dg >= -32, dg <= 31, drg >= -8, drg <= 7, dbg >= -8, dbg <= 7 {
                        out.append(0x80 | UInt8(dg + 32))
                        out.append(UInt8(drg + 8) << 4 | UInt8(dbg + 8))
                    } else {
                        out += [0xFE, r, g, b]
                    }
                } else {
                    out += [0xFF, r, g, b, a]
                }
            }
            previous = pixel
        }
        out += [0, 0, 0, 0, 0, 0, 0, 1]
        return Data(out)
    }
}
