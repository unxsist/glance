import Foundation
import GlanceCore

/// The painted aircraft of the icon set (`icon-plane-48` and its
/// siblings, drawn nose up) turned to a heading and shrunk for the scope.
/// Turning and colouring a sprite is done once per heading step and kept.
enum OverheadSprites {
    /// Headings are drawn in steps of this many degrees: fine enough that
    /// a turn looks like a turn, coarse enough that the cache stays small.
    static let step = 10.0

    private struct Key: Hashable {
        var source: ObjectIdentifier
        var size: Int
        var heading: Int
        var ramp: Ramp
    }

    private static let lock = NSLock()
    private static var cache: [Key: Bitmap] = [:]
    // Holds the sources so their identifiers are never reused while cached.
    private static var sources: [ObjectIdentifier: Bitmap] = [:]

    static func artName(_ shape: Aircraft.Shape) -> String {
        switch shape {
        case .airliner: return "icon-plane-48"
        case .light: return "icon-plane-light-48"
        case .helicopter: return "icon-helicopter-48"
        }
    }

    /// Draws the aircraft centred on `center`, `size` pixels from nose to
    /// tail, pointing along `heading` (degrees clockwise from up).
    /// Without the art it draws a plain dart, so the page still reads.
    static func draw(
        _ canvas: Canvas, _ context: RenderContext, shape: Aircraft.Shape, center: Point, size: Int, heading: Double,
        _ color: Color, opacity: Double = 1
    ) {
        guard let art = HUD.art(context, artName(shape)) else {
            let a = heading * .pi / 180, r = Double(size) / 2
            func at(_ along: Double, _ across: Double) -> Point {
                Point(center.x + Int((along * sin(a) + across * cos(a)).rounded()), center.y + Int((-along * cos(a) + across * sin(a)).rounded()))
            }
            canvas.fillPolygon([at(r, 0), at(-r, r * 0.7), at(-r * 0.4, 0), at(-r, -r * 0.7)], color.faded(opacity))
            return
        }
        let sprite = turned(art, size: size, heading: heading, ramp: Ramp.glyph(color, theme: context.theme))
        canvas.draw(sprite, at: Point(center.x - sprite.width / 2, center.y - sprite.height / 2), opacity: opacity)
    }

    static func turned(_ art: Bitmap, size: Int, heading: Double, ramp: Ramp) -> Bitmap {
        var index = Int((heading / step).rounded()) % Int(360 / step)
        if index < 0 { index += Int(360 / step) }
        let key = Key(source: ObjectIdentifier(art), size: size, heading: index, ramp: ramp)
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let made = rotated(art, size: size, degrees: Double(index) * step).colorized(ramp)
        lock.lock()
        if cache.count >= 640 {
            cache.removeAll()
            sources.removeAll()
        }
        cache[key] = made
        sources[key.source] = art
        lock.unlock()
        return made
    }

    /// `art` scaled so its side is `size` pixels and turned clockwise by
    /// `degrees`, on a canvas large enough for any angle. Each output pixel
    /// averages a 4x4 grid of samples of the source, so the small result
    /// keeps the smooth edge of the painted original.
    static func rotated(_ art: Bitmap, size: Int, degrees: Double) -> Bitmap {
        let side = Int((Double(size) * 1.42).rounded(.up)) | 1
        let out = Bitmap(width: side, height: side)
        guard art.width > 0, art.height > 0, size > 0 else { return out }
        let scale = Double(max(art.width, art.height)) / Double(size)
        let a = degrees * .pi / 180
        let ca = cos(a), sa = sin(a)
        let half = Double(side) / 2
        let sx0 = Double(art.width) / 2, sy0 = Double(art.height) / 2
        let grid = 4
        for y in 0..<side {
            for x in 0..<side {
                var r = 0.0, g = 0.0, b = 0.0, alpha = 0.0
                for j in 0..<grid {
                    for i in 0..<grid {
                        let dx = Double(x) + (Double(i) + 0.5) / Double(grid) - half
                        let dy = Double(y) + (Double(j) + 0.5) / Double(grid) - half
                        // Back through the turn into the source.
                        let sx = Int(((dx * ca + dy * sa) * scale + sx0).rounded(.down))
                        let sy = Int(((-dx * sa + dy * ca) * scale + sy0).rounded(.down))
                        guard sx >= 0, sy >= 0, sx < art.width, sy < art.height else { continue }
                        let p = art.pixels[sy * art.width + sx]
                        let pa = Double(p & 0xFF)
                        r += Double(p >> 24) * pa
                        g += Double((p >> 16) & 0xFF) * pa
                        b += Double((p >> 8) & 0xFF) * pa
                        alpha += pa
                    }
                }
                guard alpha > 0 else { continue }
                out.pixels[y * side + x] = Color(
                    r: UInt8(min(255, r / alpha)), g: UInt8(min(255, g / alpha)), b: UInt8(min(255, b / alpha)),
                    a: UInt8(min(255, alpha / Double(grid * grid)))
                ).packed
            }
        }
        return out
    }
}
