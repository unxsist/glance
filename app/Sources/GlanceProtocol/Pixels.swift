import Foundation
import GlanceCore

/// RGB565 helpers and the exact pixel codecs.
public enum Pixels {
    /// The bitmap as RGB565 values (row-major), the way the panel will show
    /// it. Alpha is ignored: screens paint every pixel opaque.
    public static func rgb565(_ bitmap: Bitmap) -> [UInt16] {
        bitmap.pixels.map { p in
            UInt16((p >> 16) & 0xF800) | UInt16((p >> 13) & 0x07E0) | UInt16((p >> 11) & 0x001F)
        }
    }

    /// RGB565 values as wire bytes, high byte first.
    public static func bigEndianBytes(_ values: [UInt16]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: values.count * 2)
        for (i, v) in values.enumerated() {
            out[2 * i] = UInt8(v >> 8)
            out[2 * i + 1] = UInt8(v & 0xFF)
        }
        return out
    }

    /// Expands RGB565 back to an opaque bitmap, e.g. to show a virtual board.
    public static func bitmap(_ values: [UInt16], width: Int, height: Int) -> Bitmap {
        Bitmap(width: width, height: height, pixels: values.map { v in
            let r = UInt32(v >> 11) & 0x1F, g = UInt32(v >> 5) & 0x3F, b = UInt32(v) & 0x1F
            // Replicate the top bits into the low ones so white stays white.
            let r8 = r << 3 | r >> 2, g8 = g << 2 | g >> 4, b8 = b << 3 | b >> 2
            return r8 << 24 | g8 << 16 | b8 << 8 | 0xFF
        })
    }

    /// Appends one run of pixels as RLE565 to `out`. Runs of two or more equal
    /// pixels become repeats; everything else is gathered into literals.
    public static func appendRLE(_ px: ArraySlice<UInt16>, to out: inout [UInt8]) {
        var i = px.startIndex
        let end = px.endIndex
        var literalStart = i
        func flushLiteral(upTo stop: Int) {
            var s = literalStart
            while s < stop {
                let n = min(128, stop - s)
                out.append(UInt8(n - 1))
                for k in s..<s + n { out.append(UInt8(px[k] >> 8)); out.append(UInt8(px[k] & 0xFF)) }
                s += n
            }
        }
        while i < end {
            let v = px[i]
            var j = i + 1
            while j < end, px[j] == v, j - i < 129 { j += 1 }
            if j - i >= 2 {
                flushLiteral(upTo: i)
                out.append(0x80 | UInt8(j - i - 2))
                out.append(UInt8(v >> 8)); out.append(UInt8(v & 0xFF))
                literalStart = j
            }
            i = j
        }
        flushLiteral(upTo: end)
    }

    /// Size `appendRLE` would produce, without building it.
    public static func rleSize(_ px: ArraySlice<UInt16>) -> Int {
        var size = 0
        var literal = 0
        var i = px.startIndex
        let end = px.endIndex
        func flush() {
            size += literal * 2 + (literal + 127) / 128
            literal = 0
        }
        while i < end {
            let v = px[i]
            var j = i + 1
            while j < end, px[j] == v, j - i < 129 { j += 1 }
            if j - i >= 2 {
                flush()
                size += 3
            } else {
                literal += 1
            }
            i = j
        }
        flush()
        return size
    }

    /// The pixels of a DEFLATE565 DRAW's data, or nil when the stream is not
    /// a good one (the firmware's `gz_inflate` returns false).
    public static func inflate565(_ data: [UInt8], width: Int, height: Int) -> [UInt16]? {
        guard !data.isEmpty, let bytes = Inflate.inflate(data, count: width * height * 2) else { return nil }
        return (0..<width * height).map { UInt16(bytes[2 * $0]) << 8 | UInt16(bytes[2 * $0 + 1]) }
    }

    /// The pixels a DRAW paints, row by row, or nil when the board would
    /// count it as bad (the firmware's `gp_parse_draw`, then `gj_decode_wire`
    /// for JPEG and `gz_inflate` for DEFLATE565): out of bounds, an unknown
    /// encoding, not exactly `w * h` pixels. See `drawn` for what such a
    /// DRAW leaves on the panel.
    public static func decode(_ d: DrawCommand, width: Int = Wire.width, height: Int = Wire.height) -> [UInt16]? {
        guard d.w > 0, d.h > 0, d.x + d.w <= width, d.y + d.h <= height else { return nil }
        if d.encoding == .jpeg { return JPEGDecoder.decodeWire(d.data, width: d.w, height: d.h) }
        if d.encoding == .deflate565 { return inflate565(d.data, width: d.w, height: d.h) }
        guard validate(d, width: width, height: height) else { return nil }
        var out = [UInt16](repeating: 0, count: d.w * d.h)
        var shifted = d
        shifted.x = 0
        shifted.y = 0
        apply(shifted, to: &out, width: d.w)
        return out
    }

    /// What a DRAW puts on the panel: its pixels in row-major order, and
    /// whether the board took it. Nil when it draws nothing (out of bounds,
    /// an unknown encoding, not exactly `w * h` pixels, a bad JPEG). The
    /// one case with pixels and `complete` false is a DEFLATE565 stream
    /// that goes wrong after its first window: firmware 0.5 draws while it
    /// inflates, so the windows before the fault are on the panel
    /// (`Inflate.inflateDrawn`); the board counts the DRAW as bad all the same.
    public static func drawn(_ d: DrawCommand, width: Int = Wire.width, height: Int = Wire.height) -> (pixels: [UInt16], complete: Bool)? {
        guard d.encoding == .deflate565 else { return decode(d, width: width, height: height).map { ($0, true) } }
        guard d.w > 0, d.h > 0, d.x + d.w <= width, d.y + d.h <= height, !d.data.isEmpty else { return nil }
        let r = Inflate.inflateDrawn(d.data, count: d.w * d.h * 2)
        if r.bytes.isEmpty { return nil }
        return ((0..<r.bytes.count / 2).map { UInt16(r.bytes[2 * $0]) << 8 | UInt16(r.bytes[2 * $0 + 1]) }, r.complete)
    }

    /// Checks a DRAW exactly like the firmware's `gp_parse_draw`: in bounds,
    /// a known encoding, exactly `w * h` pixels. JPEG and DEFLATE565 data is
    /// decoded to find out (`decode` does that once and keeps the pixels).
    public static func validate(_ d: DrawCommand, width: Int = Wire.width, height: Int = Wire.height) -> Bool {
        guard d.w > 0, d.h > 0, d.x + d.w <= width, d.y + d.h <= height else { return false }
        let total = d.w * d.h
        switch d.encoding {
        case .raw565:
            return d.data.count == total * 2
        case .rle565:
            var count = 0, i = 0
            while i < d.data.count {
                let c = d.data[i]
                i += 1
                let n = c < 0x80 ? Int(c) + 1 : Int(c & 0x7F) + 2
                let bytes = c < 0x80 ? n * 2 : 2
                if i + bytes > d.data.count || count + n > total { return false }
                i += bytes
                count += n
            }
            return count == total
        case .jpeg:
            return JPEGDecoder.decodeWire(d.data, width: d.w, height: d.h) != nil
        case .deflate565:
            return inflate565(d.data, width: d.w, height: d.h) != nil
        default:
            return false
        }
    }

    /// Paints a validated DRAW into a row-major RGB565 framebuffer.
    public static func apply(_ d: DrawCommand, to fb: inout [UInt16], width: Int = Wire.width) {
        if d.encoding == .jpeg {
            guard let px = JPEGDecoder.decodeWire(d.data, width: d.w, height: d.h) else { return }
            paste(px, into: &fb, at: d.rect, width: width)
            return
        }
        if d.encoding == .deflate565 {
            guard let px = inflate565(d.data, width: d.w, height: d.h) else { return }
            paste(px, into: &fb, at: d.rect, width: width)
            return
        }
        var cursor = 0
        func put(_ v: UInt16) {
            fb[(d.y + cursor / d.w) * width + d.x + cursor % d.w] = v
            cursor += 1
        }
        let data = d.data
        if d.encoding == .raw565 {
            for k in 0..<d.w * d.h { put(UInt16(data[2 * k]) << 8 | UInt16(data[2 * k + 1])) }
            return
        }
        var i = 0
        while i < data.count {
            let c = data[i]
            i += 1
            if c < 0x80 {
                for _ in 0...Int(c) {
                    put(UInt16(data[i]) << 8 | UInt16(data[i + 1]))
                    i += 2
                }
            } else {
                let v = UInt16(data[i]) << 8 | UInt16(data[i + 1])
                i += 2
                for _ in 0..<Int(c & 0x7F) + 2 { put(v) }
            }
        }
    }

    /// Copies a `rect`-sized block of pixels into a framebuffer, or the
    /// first part of one (row by row, the last row possibly cut short).
    public static func paste(_ px: [UInt16], into fb: inout [UInt16], at rect: Rect, width: Int = Wire.width) {
        if px.count < rect.w * rect.h {
            for (k, v) in px.enumerated() { fb[(rect.y + k / rect.w) * width + rect.x + k % rect.w] = v }
            return
        }
        for row in 0..<rect.h {
            let dst = (rect.y + row) * width + rect.x
            fb.replaceSubrange(dst..<dst + rect.w, with: px[(row * rect.w)..<((row + 1) * rect.w)])
        }
    }
}
