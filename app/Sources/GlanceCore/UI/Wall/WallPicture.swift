import Foundation

/// A wall as it looks on the desk: each board's picture in its bezel, the
/// boards where the arrangement puts them, on a dark background. Used by
/// the simulator (README pictures) and the wall screenshot.
public enum WallPicture {
    /// - Parameters:
    ///   - parts: each board's 320x240 picture by id; a missing id is a dark
    ///     board (unplugged).
    ///   - bezel: the board picture (`app/Support/bezel.png`, 2 px a panel
    ///     pixel, its opening at `outline.screenX * 2`), or nil for none.
    ///   - scale: output pixels per panel pixel.
    public static func render(parts: [String: Bitmap], geometry g: WallGeometry, bezel: Bitmap?, scale k: Int,
                              background: Color = Color(0x0B0B10)) -> Bitmap {
        let o = g.outline
        let margin = bezel == nil ? 8.0 : 26.0
        let xs = g.outlines.values.map(\.x), ys = g.outlines.values.map(\.y)
        var minX = (xs.min() ?? 0) - margin, minY = (ys.min() ?? 0) - margin
        var maxX = (xs.max() ?? 0) + o.width + margin, maxY = (ys.max() ?? 0) + o.height + margin
        if bezel == nil {
            minX = -margin; minY = -margin
            maxX = Double(g.width) + margin; maxY = Double(g.height) + margin
        }
        let width = Int(((maxX - minX) * Double(k)).rounded()), height = Int(((maxY - minY) * Double(k)).rounded())
        let out = Canvas(width: width, height: height, fill: background)
        let art = bezel.map { resampled($0, width: Int((o.width * Double(k)).rounded()), height: Int((o.height * Double(k)).rounded())) }
        for id in g.boards {
            guard let r = g.screens[id] else { continue }
            let sx = Int(((Double(r.x) - minX) * Double(k)).rounded()), sy = Int(((Double(r.y) - minY) * Double(k)).rounded())
            if let part = parts[id] {
                out.draw(k == 1 ? part : part.scaled(width: r.w * k, height: r.h * k), at: Point(sx, sy))
            } else {
                out.fill(Rect(sx, sy, r.w * k, r.h * k), Color(0x050507))
            }
            guard let art, let origin = g.outlines[id] else { continue }
            let bx = Int(((origin.x - minX) * Double(k)).rounded()), by = Int(((origin.y - minY) * Double(k)).rounded())
            let frame = (g.slot(id)?.flipped ?? false) ? Bitmap(width: art.width, height: art.height, pixels: art.pixels.reversed()) : art.copy()
            // The opening is cut out so the glass shows through.
            let hole = Rect(sx - bx, sy - by, r.w * k, r.h * k).intersection(frame.bounds)
            if !hole.isEmpty {
                for y in hole.y..<hole.maxY { for x in hole.x..<hole.maxX { frame.pixels[y * frame.width + x] = 0 } }
            }
            out.draw(frame, at: Point(bx, by))
        }
        return out.bitmap
    }

    /// Bilinear resampling (smooth both ways), for photographs and the bezel.
    public static func resampled(_ src: Bitmap, width: Int, height: Int) -> Bitmap {
        guard width > 0, height > 0, src.width > 0, src.height > 0 else { return Bitmap(width: max(0, width), height: max(0, height)) }
        if width <= src.width, height <= src.height { return src.scaled(width: width, height: height) }
        let out = Bitmap(width: width, height: height)
        let sw = src.width, sh = src.height
        src.pixels.withUnsafeBufferPointer { s in
            out.pixels.withUnsafeMutableBufferPointer { d in
                for y in 0..<height {
                    let fy = (Double(y) + 0.5) * Double(sh) / Double(height) - 0.5
                    let y0 = max(0, min(sh - 1, Int(fy.rounded(.down)))), y1 = min(sh - 1, y0 + 1)
                    let wy = max(0, min(1, fy - Double(y0)))
                    for x in 0..<width {
                        let fx = (Double(x) + 0.5) * Double(sw) / Double(width) - 0.5
                        let x0 = max(0, min(sw - 1, Int(fx.rounded(.down)))), x1 = min(sw - 1, x0 + 1)
                        let wx = max(0, min(1, fx - Double(x0)))
                        let a = s[y0 * sw + x0], b = s[y0 * sw + x1], c = s[y1 * sw + x0], e = s[y1 * sw + x1]
                        var px: UInt32 = 0
                        for shift in stride(from: 24, through: 0, by: -8) {
                            let ch = { (p: UInt32) in Double(p >> UInt32(shift) & 0xFF) }
                            let v = (ch(a) * (1 - wx) + ch(b) * wx) * (1 - wy) + (ch(c) * (1 - wx) + ch(e) * wx) * wy
                            px |= UInt32(max(0, min(255, v.rounded()))) << UInt32(shift)
                        }
                        d[y * width + x] = px
                    }
                }
            }
        }
        return out
    }
}
