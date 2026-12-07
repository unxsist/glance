import Foundation
import GlanceCore

public enum GIFError: Error, Equatable {
    case notGIF
    case truncated
    case tooLarge
    case noFrames
}

/// A decoded GIF: every frame fully composited at the logical screen size.
public struct GIFImage {
    public struct Frame {
        public var bitmap: Bitmap
        /// Seconds to show this frame.
        public var delay: TimeInterval
    }

    public var width: Int
    public var height: Int
    public var frames: [Frame]
    /// NETSCAPE loop count: 0 loops forever, nil means play once.
    public var loopCount: Int?

    public var duration: TimeInterval { frames.reduce(0) { $0 + $1.delay } }

    /// The frame showing `seconds` into the animation (looping).
    public func frameIndex(at seconds: TimeInterval) -> Int {
        guard frames.count > 1, duration > 0 else { return 0 }
        var t = seconds.truncatingRemainder(dividingBy: duration)
        if t < 0 { t += duration }
        for (i, f) in frames.enumerated() {
            if t < f.delay { return i }
            t -= f.delay
        }
        return frames.count - 1
    }
}

/// Pure-Swift GIF reader: GIF87a and GIF89a, global and local colour
/// tables, interlacing, transparency, frame delays and all three disposal
/// methods, composited the way browsers and ImageMagick's `-coalesce` do.
/// Bad input throws or yields the frames decoded so far; it never traps.
public enum GIFDecoder {
    /// Refuse logical screens above this many pixels.
    public static let maxPixels = 4096 * 4096
    /// Stop adding frames once they hold this many pixels in total.
    public static let maxTotalPixels = 48_000_000

    /// Browsers show frames with a delay of 0 or 1 hundredths for 0.1 s.
    static func delay(centiseconds: Int) -> TimeInterval {
        centiseconds <= 1 ? 0.1 : Double(centiseconds) / 100
    }

    public static func decode(_ data: Data) throws -> GIFImage {
        var r = Reader(bytes: [UInt8](data))
        guard let sig = r.bytes(6), sig.starts(with: Array("GIF".utf8)) else { throw GIFError.notGIF }
        guard let width = r.u16(), let height = r.u16(), let packed = r.u8(), let background = r.u8(), r.u8() != nil else {
            throw GIFError.truncated
        }
        _ = background  // composited over transparency, as browsers do
        guard width > 0, height > 0, width * height <= maxPixels else { throw GIFError.tooLarge }
        var global: [UInt32]?
        if packed & 0x80 != 0 {
            global = try colorTable(&r, size: 2 << Int(packed & 7))
        }

        var canvas = [UInt32](repeating: 0, count: width * height)
        var frames: [GIFImage.Frame] = []
        var loopCount: Int?
        // Graphics control for the next image.
        var disposal = 0, transparent: Int? = nil, delayCS = 0
        var totalPixels = 0

        loop: while let tag = r.u8() {
            switch tag {
            case 0x21:
                guard let label = r.u8() else { break loop }
                if label == 0xF9 {
                    guard let block = r.subBlocks(), block.count >= 4 else { break loop }
                    disposal = Int(block[0] >> 2) & 7
                    delayCS = Int(block[1]) | Int(block[2]) << 8
                    transparent = block[0] & 1 != 0 ? Int(block[3]) : nil
                } else if label == 0xFF {
                    guard let first = r.subBlock() else { break loop }
                    let app = String(decoding: first, as: UTF8.self)
                    while let sub = r.subBlock() {
                        if (app.hasPrefix("NETSCAPE2.0") || app.hasPrefix("ANIMEXTS1.0")), sub.count >= 3, sub[0] == 1 {
                            loopCount = Int(sub[1]) | Int(sub[2]) << 8
                        }
                    }
                } else {
                    guard r.subBlocks() != nil else { break loop }
                }
            case 0x2C:
                guard let fx = r.u16(), let fy = r.u16(), let fw = r.u16(), let fh = r.u16(), let fp = r.u8() else { break loop }
                var table = global
                if fp & 0x80 != 0 {
                    guard let local = try? colorTable(&r, size: 2 << Int(fp & 7)) else { break loop }
                    table = local
                }
                guard let minCode = r.u8(), let lzw = r.subBlocks() else { break loop }
                // A frame larger than any screen is corrupt; do not allocate for it.
                guard fw * fh <= maxPixels else { break loop }
                let indices = decompress(lzw, minCodeSize: Int(minCode), pixelCount: fw * fh)
                let palette = table ?? grayscale

                // Disposal 3 needs the canvas as it was before this frame.
                let before = disposal == 3 ? canvas : nil
                let rows = fp & 0x40 != 0 ? interlacedRows(fh) : Array(0..<fh)
                for (srcRow, y) in rows.enumerated() {
                    let cy = fy + y
                    guard cy < height else { continue }
                    for x in 0..<fw {
                        let cx = fx + x
                        guard cx < width else { continue }
                        let i = srcRow * fw + x
                        guard i < indices.count else { break }
                        let index = Int(indices[i])
                        if index == transparent { continue }
                        canvas[cy * width + cx] = index < palette.count ? palette[index] : 0x0000_00FF
                    }
                }
                frames.append(GIFImage.Frame(bitmap: Bitmap(width: width, height: height, pixels: canvas), delay: delay(centiseconds: delayCS)))
                totalPixels += width * height
                if totalPixels >= maxTotalPixels { break loop }

                switch disposal {
                case 2:
                    // Clipped to the screen: frames may lie partly (or, in
                    // broken files, wholly) outside it.
                    if fy < height, fx < width {
                        for y in fy..<min(height, fy + fh) {
                            for x in fx..<min(width, fx + fw) { canvas[y * width + x] = 0 }
                        }
                    }
                case 3:
                    if let before { canvas = before }
                default:
                    break
                }
                disposal = 0
                transparent = nil
                delayCS = 0
            case 0x3B:
                break loop
            default:
                // Unknown block: the stream is corrupt from here on.
                break loop
            }
        }
        guard !frames.isEmpty else { throw GIFError.noFrames }
        return GIFImage(width: width, height: height, frames: frames, loopCount: loopCount)
    }

    private static let grayscale: [UInt32] = (0..<256).map { UInt32($0) << 24 | UInt32($0) << 16 | UInt32($0) << 8 | 0xFF }

    private static func colorTable(_ r: inout Reader, size: Int) throws -> [UInt32] {
        guard let raw = r.bytes(size * 3) else { throw GIFError.truncated }
        return (0..<size).map { i in
            UInt32(raw[i * 3]) << 24 | UInt32(raw[i * 3 + 1]) << 16 | UInt32(raw[i * 3 + 2]) << 8 | 0xFF
        }
    }

    /// Row order of an interlaced image: every 8th from 0, every 8th from 4,
    /// every 4th from 2, every 2nd from 1.
    static func interlacedRows(_ height: Int) -> [Int] {
        var rows: [Int] = []
        for (start, step) in [(0, 8), (4, 8), (2, 4), (1, 2)] {
            rows += Array(stride(from: start, to: height, by: step))
        }
        return rows
    }

    /// Variable-width LZW as GIF uses it. Returns up to `pixelCount` colour
    /// indices; a truncated or corrupt stream returns what it decoded.
    static func decompress(_ data: [UInt8], minCodeSize: Int, pixelCount: Int) -> [UInt8] {
        guard (1...11).contains(minCodeSize) else { return [] }
        let clear = 1 << minCodeSize, end = clear + 1
        var out = [UInt8]()
        out.reserveCapacity(pixelCount)
        // The table stores each code as (prefix code, last byte, length).
        var prefix = [Int](repeating: -1, count: 4096)
        var suffix = [UInt8](repeating: 0, count: 4096)
        var length = [Int](repeating: 0, count: 4096)
        for i in 0..<clear {
            suffix[i] = UInt8(truncatingIfNeeded: i)
            length[i] = 1
        }
        var next = end + 1
        var size = minCodeSize + 1
        var previous = -1
        var bitBuffer = 0, bitCount = 0, pos = 0
        var scratch = [UInt8](repeating: 0, count: 4096)

        func firstByte(_ code: Int) -> UInt8 {
            var c = code
            while prefix[c] >= 0 { c = prefix[c] }
            return suffix[c]
        }

        while out.count < pixelCount {
            while bitCount < size {
                guard pos < data.count else { return out }
                bitBuffer |= Int(data[pos]) << bitCount
                pos += 1
                bitCount += 8
            }
            let code = bitBuffer & ((1 << size) - 1)
            bitBuffer >>= size
            bitCount -= size

            if code == clear {
                next = end + 1
                size = minCodeSize + 1
                previous = -1
                continue
            }
            if code == end { break }

            var emit: Int
            if previous < 0 {
                guard code < clear else { return out }
                out.append(UInt8(truncatingIfNeeded: code))
                previous = code
                continue
            } else if code < next {
                emit = code
                if next < 4096 {
                    prefix[next] = previous
                    suffix[next] = firstByte(code)
                    length[next] = length[previous] + 1
                    next += 1
                }
            } else if code == next, next < 4096 {
                // The KwKwK case: the code being defined right now.
                prefix[next] = previous
                suffix[next] = firstByte(previous)
                length[next] = length[previous] + 1
                next += 1
                emit = code
            } else {
                return out  // corrupt
            }
            // Write the string for `emit`, last byte first, into scratch.
            let n = length[emit]
            var c = emit
            var k = n - 1
            while k >= 0, c >= 0 {
                scratch[k] = suffix[c]
                c = prefix[c]
                k -= 1
            }
            out.append(contentsOf: scratch[0..<min(n, pixelCount - out.count)])
            previous = emit
            if next == 1 << size, size < 12 { size += 1 }
        }
        return out
    }

    struct Reader {
        let bytes: [UInt8]
        var pos = 0

        mutating func u8() -> UInt8? {
            guard pos < bytes.count else { return nil }
            defer { pos += 1 }
            return bytes[pos]
        }

        mutating func u16() -> Int? {
            guard pos + 2 <= bytes.count else { return nil }
            defer { pos += 2 }
            return Int(bytes[pos]) | Int(bytes[pos + 1]) << 8
        }

        mutating func bytes(_ n: Int) -> [UInt8]? {
            guard n >= 0, pos + n <= bytes.count else { return nil }
            defer { pos += n }
            return Array(bytes[pos..<pos + n])
        }

        /// One data sub-block, or nil at the terminator (or end of data).
        mutating func subBlock() -> [UInt8]? {
            guard let n = u8(), n > 0 else { return nil }
            return bytes(Int(n))
        }

        /// All sub-blocks up to the terminator, joined. Nil if truncated
        /// before any data.
        mutating func subBlocks() -> [UInt8]? {
            var out: [UInt8] = []
            while true {
                guard let n = u8() else { return out.isEmpty ? nil : out }
                if n == 0 { return out }
                guard let chunk = bytes(Int(n)) else {
                    out += bytes[pos...]
                    pos = bytes.count
                    return out
                }
                out += chunk
            }
        }
    }
}
