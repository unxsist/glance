import Foundation

public enum BlendMode: Sendable {
    /// Standard "source over" alpha compositing.
    case normal
    /// Adds light: source colour times its alpha is added to the destination.
    /// Use for glows, neon and scan effects.
    case add
}

public enum TextAlign: Sendable {
    case left, center, right
}

/// Immediate-mode 2D drawing onto a `Bitmap`. Pure Swift, so screens render
/// identically on the Mac, in the Linux simulator and in tests.
///
/// Coordinates are pixels with the origin at the top left. Everything is
/// clipped to `clip`, which starts as the whole bitmap.
public final class Canvas {
    public let bitmap: Bitmap
    public private(set) var clip: Rect

    public var width: Int { bitmap.width }
    public var height: Int { bitmap.height }
    public var bounds: Rect { bitmap.bounds }

    public init(_ bitmap: Bitmap) {
        self.bitmap = bitmap
        self.clip = bitmap.bounds
    }

    public convenience init(width: Int, height: Int, fill: Color = .black) {
        self.init(Bitmap(width: width, height: height, fill: fill))
    }

    /// Marks `rect` (within the clip) as a photograph or video, so the link
    /// may send it lossy. See `Bitmap.photoRegions`.
    public func markPhoto(_ rect: Rect) {
        let r = rect.intersection(clip)
        if !r.isEmpty { bitmap.photoRegions.append(r) }
    }

    /// Takes `rect` out of the photo regions again, e.g. for text drawn over
    /// a picture, which should stay sharp.
    public func markExact(_ rect: Rect) {
        guard !bitmap.photoRegions.isEmpty else { return }
        var out: [Rect] = []
        for r in bitmap.photoRegions {
            let cut = r.intersection(rect)
            guard !cut.isEmpty else { out.append(r); continue }
            // What is left of r around the cut: above, below, left, right.
            let pieces = [Rect(r.x, r.y, r.w, cut.y - r.y), Rect(r.x, cut.maxY, r.w, r.maxY - cut.maxY),
                          Rect(r.x, cut.y, cut.x - r.x, cut.h), Rect(cut.maxX, cut.y, r.maxX - cut.maxX, cut.h)]
            out += pieces.filter { !$0.isEmpty }
        }
        bitmap.photoRegions = out
    }

    /// Runs `body` with drawing limited to `rect` (intersected with the current clip).
    public func withClip(_ rect: Rect, _ body: () -> Void) {
        let saved = clip
        clip = clip.intersection(rect)
        if !clip.isEmpty { body() }
        clip = saved
    }

    // MARK: Pixels

    /// Blends one pixel. `coverage` (0...255) scales the colour's alpha and is
    /// how antialiased shapes and glyphs draw their edges.
    @inline(__always)
    public func blend(_ x: Int, _ y: Int, _ color: Color, coverage: Int = 255, mode: BlendMode = .normal) {
        guard x >= clip.x, x < clip.maxX, y >= clip.y, y < clip.maxY else { return }
        let sa = Int(color.a) * coverage / 255
        guard sa > 0 else { return }
        let i = y * bitmap.width + x
        let d = bitmap.pixels[i]
        let dr = Int(d >> 24), dg = Int((d >> 16) & 0xFF), db = Int((d >> 8) & 0xFF), da = Int(d & 0xFF)
        switch mode {
        case .normal:
            if sa == 255 {
                bitmap.pixels[i] = color.packed | 0xFF
                return
            }
            if da == 255 {
                let inv = 255 - sa
                let r = (Int(color.r) * sa + dr * inv) / 255
                let g = (Int(color.g) * sa + dg * inv) / 255
                let b = (Int(color.b) * sa + db * inv) / 255
                bitmap.pixels[i] = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | 0xFF
                return
            }
            // General case: destination is itself translucent (offscreen layers).
            let outA = sa + da * (255 - sa) / 255
            guard outA > 0 else { return }
            let r = (Int(color.r) * sa + dr * da * (255 - sa) / 255) / outA
            let g = (Int(color.g) * sa + dg * da * (255 - sa) / 255) / outA
            let b = (Int(color.b) * sa + db * da * (255 - sa) / 255) / outA
            bitmap.pixels[i] = UInt32(min(255, r)) << 24 | UInt32(min(255, g)) << 16 | UInt32(min(255, b)) << 8 | UInt32(outA)
        case .add:
            let r = min(255, dr + Int(color.r) * sa / 255)
            let g = min(255, dg + Int(color.g) * sa / 255)
            let b = min(255, db + Int(color.b) * sa / 255)
            bitmap.pixels[i] = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | UInt32(max(da, sa))
        }
    }

    // MARK: Rectangles and lines

    public func clear(_ color: Color = .black) {
        markExact(clip)
        let packed = color.packed
        for y in clip.y..<clip.maxY {
            for x in clip.x..<clip.maxX { bitmap.pixels[y * bitmap.width + x] = packed }
        }
    }

    public func fill(_ rect: Rect, _ color: Color, mode: BlendMode = .normal) {
        let r = rect.intersection(clip)
        guard !r.isEmpty, color.a > 0 else { return }
        for y in r.y..<r.maxY {
            for x in r.x..<r.maxX { blend(x, y, color, mode: mode) }
        }
    }

    public func stroke(_ rect: Rect, _ color: Color, width: Int = 1, mode: BlendMode = .normal) {
        guard !rect.isEmpty else { return }
        let t = min(width, min(rect.w, rect.h) / 2 + 1)
        fill(Rect(rect.x, rect.y, rect.w, t), color, mode: mode)
        fill(Rect(rect.x, rect.maxY - t, rect.w, t), color, mode: mode)
        fill(Rect(rect.x, rect.y + t, t, rect.h - 2 * t), color, mode: mode)
        fill(Rect(rect.maxX - t, rect.y + t, t, rect.h - 2 * t), color, mode: mode)
    }

    /// Linear gradient across `rect`, top to bottom or left to right.
    public func gradient(_ rect: Rect, from: Color, to: Color, horizontal: Bool = false, mode: BlendMode = .normal) {
        let span = max(1, (horizontal ? rect.w : rect.h) - 1)
        let r = rect.intersection(clip)
        guard !r.isEmpty else { return }
        for y in r.y..<r.maxY {
            for x in r.x..<r.maxX {
                let t = Double(horizontal ? x - rect.x : y - rect.y) / Double(span)
                blend(x, y, from.mixed(with: to, t), mode: mode)
            }
        }
    }

    /// Antialiased line with round caps.
    public func line(from a: Point, to b: Point, _ color: Color, width: Double = 1, mode: BlendMode = .normal) {
        if a.y == b.y, width == 1 {
            fill(Rect(min(a.x, b.x), a.y, abs(b.x - a.x) + 1, 1), color, mode: mode)
            return
        }
        if a.x == b.x, width == 1 {
            fill(Rect(a.x, min(a.y, b.y), 1, abs(b.y - a.y) + 1), color, mode: mode)
            return
        }
        let half = width / 2
        let pad = Int(half.rounded(.up)) + 1
        let ax = Double(a.x) + 0.5, ay = Double(a.y) + 0.5, bx = Double(b.x) + 0.5, by = Double(b.y) + 0.5
        let dx = bx - ax, dy = by - ay
        let lengthSquared = dx * dx + dy * dy
        for y in (min(a.y, b.y) - pad)...(max(a.y, b.y) + pad) {
            for x in (min(a.x, b.x) - pad)...(max(a.x, b.x) + pad) {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let t = lengthSquared == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / lengthSquared))
                let cx = ax + t * dx, cy = ay + t * dy
                let distance = ((px - cx) * (px - cx) + (py - cy) * (py - cy)).squareRoot()
                let coverage = max(0, min(1, half + 0.5 - distance))
                if coverage > 0 { blend(x, y, color, coverage: Int(coverage * 255), mode: mode) }
            }
        }
    }

    /// Connected line segments, e.g. a sparkline.
    public func polyline(_ points: [Point], _ color: Color, width: Double = 1, mode: BlendMode = .normal) {
        guard points.count > 1 else { return }
        for i in 1..<points.count { line(from: points[i - 1], to: points[i], color, width: width, mode: mode) }
    }

    // MARK: Shapes

    /// Filled polygon (even-odd rule), hard edged. Good for chamfered panels.
    public func fillPolygon(_ points: [Point], _ color: Color, mode: BlendMode = .normal) {
        guard points.count >= 3 else { return }
        let minY = max(clip.y, points.map(\.y).min()!)
        let maxY = min(clip.maxY - 1, points.map(\.y).max()!)
        guard minY <= maxY else { return }
        for y in minY...maxY {
            let scan = Double(y) + 0.5
            var crossings: [Double] = []
            for i in 0..<points.count {
                let p = points[i], q = points[(i + 1) % points.count]
                let y0 = Double(p.y), y1 = Double(q.y)
                if (y0 <= scan && y1 > scan) || (y1 <= scan && y0 > scan) {
                    crossings.append(Double(p.x) + (scan - y0) / (y1 - y0) * Double(q.x - p.x))
                }
            }
            crossings.sort()
            var i = 0
            while i + 1 < crossings.count {
                let x0 = Int(crossings[i].rounded()), x1 = Int(crossings[i + 1].rounded())
                if x1 > x0 { fill(Rect(x0, y, x1 - x0, 1), color, mode: mode) }
                i += 2
            }
        }
    }

    /// Rectangle with the corners cut at 45 degrees: the basic HUD panel shape.
    /// `cut` is the corner size; pass a per-corner tuple to cut only some.
    public func fillChamfered(_ rect: Rect, cut: Int, _ color: Color, corners: Corners = .all, mode: BlendMode = .normal) {
        fillPolygon(Canvas.chamferPath(rect, cut: cut, corners: corners), color, mode: mode)
    }

    public func strokeChamfered(_ rect: Rect, cut: Int, _ color: Color, corners: Corners = .all, width: Double = 1, mode: BlendMode = .normal) {
        var path = Canvas.chamferPath(Rect(rect.x, rect.y, rect.w - 1, rect.h - 1), cut: cut, corners: corners)
        path.append(path[0])
        polyline(path, color, width: width, mode: mode)
    }

    public struct Corners: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let topLeft = Corners(rawValue: 1)
        public static let topRight = Corners(rawValue: 2)
        public static let bottomRight = Corners(rawValue: 4)
        public static let bottomLeft = Corners(rawValue: 8)
        public static let all: Corners = [.topLeft, .topRight, .bottomRight, .bottomLeft]
    }

    static func chamferPath(_ r: Rect, cut: Int, corners: Corners) -> [Point] {
        let c = max(0, min(cut, min(r.w, r.h) / 2))
        var path: [Point] = []
        if corners.contains(.topLeft) { path += [Point(r.x, r.y + c), Point(r.x + c, r.y)] } else { path.append(Point(r.x, r.y)) }
        if corners.contains(.topRight) { path += [Point(r.maxX - c, r.y), Point(r.maxX, r.y + c)] } else { path.append(Point(r.maxX, r.y)) }
        if corners.contains(.bottomRight) { path += [Point(r.maxX, r.maxY - c), Point(r.maxX - c, r.maxY)] } else { path.append(Point(r.maxX, r.maxY)) }
        if corners.contains(.bottomLeft) { path += [Point(r.x + c, r.maxY), Point(r.x, r.maxY - c)] } else { path.append(Point(r.x, r.maxY)) }
        return path
    }

    /// Antialiased rounded rectangle.
    public func fillRounded(_ rect: Rect, radius: Int, _ color: Color, mode: BlendMode = .normal) {
        let rad = Double(max(0, min(radius, min(rect.w, rect.h) / 2)))
        let r = rect.intersection(clip)
        guard !r.isEmpty else { return }
        let cx0 = Double(rect.x) + rad, cx1 = Double(rect.maxX) - rad
        let cy0 = Double(rect.y) + rad, cy1 = Double(rect.maxY) - rad
        for y in r.y..<r.maxY {
            for x in r.x..<r.maxX {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                let dx = px < cx0 ? cx0 - px : (px > cx1 ? px - cx1 : 0)
                let dy = py < cy0 ? cy0 - py : (py > cy1 ? py - cy1 : 0)
                if dx == 0 || dy == 0 {
                    blend(x, y, color, mode: mode)
                } else {
                    let coverage = max(0, min(1, rad + 0.5 - (dx * dx + dy * dy).squareRoot()))
                    if coverage > 0 { blend(x, y, color, coverage: Int(coverage * 255), mode: mode) }
                }
            }
        }
    }

    /// Antialiased filled circle.
    public func fillCircle(center: Point, radius: Double, _ color: Color, mode: BlendMode = .normal) {
        ring(center: center, radius: radius / 2, thickness: radius, startDegrees: 0, endDegrees: 360, color, mode: mode)
    }

    /// Antialiased ring segment: the building block of gauges and dials.
    /// `radius` is the middle of the stroke. Angles are in degrees, clockwise,
    /// with 0 at 12 o'clock. A sweep of 360 or more draws the full ring.
    public func ring(
        center: Point, radius: Double, thickness: Double,
        startDegrees: Double, endDegrees: Double, _ color: Color, mode: BlendMode = .normal
    ) {
        let outer = radius + thickness / 2
        let inner = max(0, radius - thickness / 2)
        let sweep = endDegrees - startDegrees
        guard sweep > 0, outer > 0 else { return }
        let full = sweep >= 360
        let reach = Int(outer.rounded(.up)) + 1
        let cx = Double(center.x) + 0.5, cy = Double(center.y) + 0.5
        for y in (center.y - reach)...(center.y + reach) {
            for x in (center.x - reach)...(center.x + reach) {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                let distance = (dx * dx + dy * dy).squareRoot()
                var coverage = min(1, outer + 0.5 - distance)
                if inner > 0 { coverage = min(coverage, distance - inner + 0.5) }
                guard coverage > 0 else { continue }
                if !full {
                    // Angle clockwise from 12 o'clock, measured from the start angle.
                    var angle = atan2(dx, -dy) * 180 / .pi - startDegrees
                    angle = angle.truncatingRemainder(dividingBy: 360)
                    if angle < 0 { angle += 360 }
                    // Soften the two ends over about one pixel of arc.
                    let pixel = 180 / (.pi * max(1, distance))
                    let inside = angle <= sweep
                        ? min(angle, sweep - angle) / pixel + 0.5
                        : 0.5 - min(angle - sweep, 360 - angle) / pixel
                    coverage = min(coverage, max(0, min(1, inside)))
                    guard coverage > 0 else { continue }
                }
                blend(x, y, color, coverage: Int(coverage * 255), mode: mode)
            }
        }
    }

    // MARK: Images

    /// Draws `image` with its top-left at `point`.
    /// - Parameters:
    ///   - source: part of the image to draw; defaults to all of it.
    ///   - tint: replaces the image's colour, keeping its alpha (for one-colour icons).
    ///   - opacity: 0...1 multiplier on the image's alpha.
    public func draw(
        _ image: Bitmap, at point: Point, source: Rect? = nil,
        tint: Color? = nil, opacity: Double = 1, mode: BlendMode = .normal
    ) {
        let src = (source ?? image.bounds).intersection(image.bounds)
        let level = Int(max(0, min(1, opacity)) * 255)
        guard !src.isEmpty, level > 0 else { return }
        let y0 = max(0, clip.y - point.y), y1 = min(src.h, clip.maxY - point.y)
        let x0 = max(0, clip.x - point.x), x1 = min(src.w, clip.maxX - point.x)
        guard y0 < y1, x0 < x1 else { return }
        for r in image.photoRegions {
            markPhoto(Rect(r.x - src.x + point.x, r.y - src.y + point.y, r.w, r.h).intersection(Rect(point.x, point.y, src.w, src.h)))
        }
        for row in y0..<y1 {
            for col in x0..<x1 {
                let p = image.pixels[(src.y + row) * image.width + src.x + col]
                guard p & 0xFF != 0 else { continue }
                var color = Color(packed: p)
                if let tint { color = Color(r: tint.r, g: tint.g, b: tint.b, a: UInt8(Int(color.a) * Int(tint.a) / 255)) }
                blend(point.x + col, point.y + row, color, coverage: level, mode: mode)
            }
        }
    }

    /// Draws `image` scaled to fill `rect`.
    public func draw(_ image: Bitmap, in rect: Rect, tint: Color? = nil, opacity: Double = 1, mode: BlendMode = .normal) {
        guard !rect.isEmpty else { return }
        if rect.w == image.width, rect.h == image.height {
            draw(image, at: Point(rect.x, rect.y), tint: tint, opacity: opacity, mode: mode)
        } else {
            draw(image.scaled(width: rect.w, height: rect.h), at: Point(rect.x, rect.y), tint: tint, opacity: opacity, mode: mode)
        }
    }

    /// Draws a frame image stretched to `rect` while keeping its corners
    /// unscaled. `insets` is the corner size in the source image. Edges and
    /// the centre stretch; set `fillCenter` false for a hollow frame.
    public func drawNineSlice(
        _ image: Bitmap, in rect: Rect, insets: Int,
        fillCenter: Bool = true, tint: Color? = nil, opacity: Double = 1, mode: BlendMode = .normal
    ) {
        let i = max(0, min(insets, min(image.width, image.height) / 2, min(rect.w, rect.h) / 2))
        let sx = [0, i, image.width - i], sw = [i, image.width - 2 * i, i]
        let sy = [0, i, image.height - i], sh = [i, image.height - 2 * i, i]
        let dx = [rect.x, rect.x + i, rect.maxX - i], dw = [i, rect.w - 2 * i, i]
        let dy = [rect.y, rect.y + i, rect.maxY - i], dh = [i, rect.h - 2 * i, i]
        for row in 0..<3 {
            for col in 0..<3 {
                if row == 1, col == 1, !fillCenter { continue }
                guard sw[col] > 0, sh[row] > 0, dw[col] > 0, dh[row] > 0 else { continue }
                let piece = image.cropped(Rect(sx[col], sy[row], sw[col], sh[row]))
                draw(piece, in: Rect(dx[col], dy[row], dw[col], dh[row]), tint: tint, opacity: opacity, mode: mode)
            }
        }
    }

    // MARK: Text

    /// Draws one line of text. `point` is the top of the line box; `point.x`
    /// is the left edge, centre or right edge depending on `align`.
    /// Text wider than `maxWidth` is cut and ends in "…".
    /// - Returns: the width drawn, in pixels.
    @discardableResult
    public func text(
        _ string: String, at point: Point, font: Font, _ color: Color,
        align: TextAlign = .left, maxWidth: Int? = nil, mode: BlendMode = .normal
    ) -> Int {
        let line = maxWidth.map { font.truncated(string, toWidth: $0) } ?? string
        let width = font.width(of: line)
        var x: Int
        switch align {
        case .left: x = point.x
        case .center: x = point.x - width / 2
        case .right: x = point.x - width
        }
        for scalar in line.unicodeScalars {
            let glyph = font.glyph(for: scalar)
            let gx = x + glyph.xOffset
            let gy = point.y + font.ascent - glyph.yOffset - glyph.height
            // Skip glyphs that are entirely outside the clip.
            if gx < clip.maxX, gx + glyph.width > clip.x, gy < clip.maxY, gy + glyph.height > clip.y {
                for row in 0..<glyph.height {
                    for col in 0..<glyph.width {
                        let coverage = Int(font.coverage[glyph.offset + row * glyph.width + col])
                        if coverage > 0 { blend(gx + col, gy + row, color, coverage: coverage, mode: mode) }
                    }
                }
            }
            x += glyph.advance
        }
        return width
    }

    /// Draws word-wrapped text inside `rect`, top-aligned.
    /// - Returns: the number of lines drawn.
    @discardableResult
    public func paragraph(
        _ string: String, in rect: Rect, font: Font, _ color: Color,
        align: TextAlign = .left, lineSpacing: Int = 0, maxLines: Int? = nil
    ) -> Int {
        let limit = min(maxLines ?? Int.max, max(1, (rect.h + lineSpacing) / (font.lineHeight + lineSpacing)))
        var lines = font.wrap(string, width: rect.w)
        if lines.count > limit {
            lines = Array(lines.prefix(limit))
            lines[limit - 1] = font.truncated(lines[limit - 1] + (font.has("…") ? "…" : "..."), toWidth: rect.w)
        }
        let anchor: Int
        switch align {
        case .left: anchor = rect.x
        case .center: anchor = rect.midX
        case .right: anchor = rect.maxX
        }
        withClip(rect) {
            for (i, line) in lines.enumerated() {
                text(line, at: Point(anchor, rect.y + i * (font.lineHeight + lineSpacing)), font: font, color, align: align)
            }
        }
        return lines.count
    }

    // MARK: Effects

    /// Darkens every other row, like a CRT. Cheap way to make flat fills look like a display.
    public func scanlines(_ rect: Rect? = nil, opacity: Double = 0.18) {
        let r = (rect ?? bounds).intersection(clip)
        let shade = Color.black.alpha(UInt8(max(0, min(1, opacity)) * 255))
        var y = r.y + (r.y % 2 == 0 ? 1 : 0)
        while y < r.maxY {
            fill(Rect(r.x, y, r.w, 1), shade)
            y += 2
        }
    }

    /// Adds a soft halo of `color` around whatever `paint` draws.
    /// `paint` receives a transparent layer the size of the canvas; paint the
    /// glowing shape there in any opaque colour. The shape itself is not
    /// drawn here, only its glow, so call your normal drawing afterwards.
    public func glow(_ color: Color, radius: Int = 4, strength: Double = 1, _ paint: (Canvas) -> Void) {
        let layer = Canvas(Bitmap(width: width, height: height, fill: .clear))
        paint(layer)
        let halo = layer.bitmap.blurred(radius: radius)
        self.draw(halo, at: Point(0, 0), tint: color, opacity: strength, mode: .add)
    }
}
