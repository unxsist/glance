import Foundation

/// A gradient map from luminance to colour: the way painted greyscale art is
/// re-coloured per theme without losing its shading. `stops` are spread
/// evenly over luminance 0...255 (first stop = black, last = white).
///
/// `Canvas.draw(tint:)` replaces colour outright and flattens the painting;
/// a ramp keeps every bevel and glow and only changes the hue.
public struct Ramp: Hashable, Sendable {
    public var stops: [Color]

    public init(_ stops: [Color]) {
        precondition(!stops.isEmpty, "a ramp needs at least one stop")
        self.stops = stops
    }

    /// The standard theme ramp for one neon colour: black maps to the theme
    /// background, dark greys to the panel colour, mid greys to `color`, and
    /// white to a hot, nearly white version of `color`.
    public static func neon(_ color: Color, theme: Theme) -> Ramp {
        Ramp([
            theme.background,
            theme.panel.mixed(with: color, 0.06),
            theme.edge.mixed(with: color, 0.35),
            color.mixed(with: theme.background, 0.25),
            color,
            color.mixed(with: .white, 0.7),
        ])
    }

    /// Ramp for emissive glyphs (icons): the bright face lands on `color`
    /// itself rather than a washed-out near-white, and only the very top of
    /// the range gets a slight hot core.
    public static func glyph(_ color: Color, theme: Theme) -> Ramp {
        Ramp([
            theme.background,
            color.mixed(with: theme.background, 0.75),
            color.mixed(with: theme.background, 0.45),
            color.mixed(with: theme.background, 0.15),
            color,
            color.mixed(with: .white, 0.3),
        ])
    }

    /// 256-entry lookup table.
    public var table: [UInt32] {
        if stops.count == 1 { return [UInt32](repeating: stops[0].packed, count: 256) }
        let segments = stops.count - 1
        return (0..<256).map { l in
            let position = Double(l) / 255 * Double(segments)
            let i = min(segments - 1, Int(position))
            return stops[i].mixed(with: stops[i + 1], position - Double(i)).packed
        }
    }
}

extension Bitmap {
    /// Re-colours greyscale art through `ramp`: each pixel's luminance picks a
    /// ramp colour, alpha is kept (and multiplied by the stop's alpha).
    public func colorized(_ ramp: Ramp) -> Bitmap {
        let lut = ramp.table
        var out = [UInt32](repeating: 0, count: pixels.count)
        for i in 0..<pixels.count {
            let p = pixels[i]
            let a = p & 0xFF
            guard a != 0 else { continue }
            let luma = (Int(p >> 24) * 77 + Int((p >> 16) & 0xFF) * 150 + Int((p >> 8) & 0xFF) * 29) >> 8
            let c = lut[luma]
            out[i] = (c & 0xFFFF_FF00) | (UInt32(Int(c & 0xFF) * Int(a) / 255))
        }
        return Bitmap(width: width, height: height, pixels: out)
    }

    /// Nine-slice composition into a new bitmap of `width` x `height`:
    /// corners keep their size (`insetX` wide, `insetY` tall), edges and
    /// centre stretch (nearest neighbour, so painted edges stay crisp).
    public func nineSliced(width: Int, height: Int, insetX: Int, insetY: Int) -> Bitmap {
        let out = Bitmap(width: width, height: height)
        guard width > 0, height > 0, self.width > 0, self.height > 0 else { return out }
        let ix = max(0, min(insetX, self.width / 2, width / 2))
        let iy = max(0, min(insetY, self.height / 2, height / 2))
        // Maps a destination coordinate to a source one along one axis.
        func map(_ d: Int, _ dst: Int, _ src: Int, _ inset: Int) -> Int {
            if d < inset { return d }
            if d >= dst - inset { return src - (dst - d) }
            let span = dst - 2 * inset, srcSpan = src - 2 * inset
            guard span > 0, srcSpan > 0 else { return min(src - 1, inset) }
            return inset + (d - inset) * srcSpan / span
        }
        let columns = (0..<width).map { map($0, width, self.width, ix) }
        for y in 0..<height {
            let sy = map(y, height, self.height, iy)
            let row = sy * self.width
            for x in 0..<width { out.pixels[y * width + x] = pixels[row + columns[x]] }
        }
        return out
    }
}

/// Process-wide cache of derived bitmaps (colourised, scaled, nine-sliced).
/// HUD chrome is drawn every frame; deriving it once per size and theme keeps
/// a frame cheap. Keys include the source bitmap's identity, so a hot reload
/// (which loads new bitmaps) naturally misses the old entries.
public final class ArtCache: @unchecked Sendable {
    public static let shared = ArtCache()

    private struct Key: Hashable {
        var source: ObjectIdentifier
        var ramp: Ramp?
        var width: Int
        var height: Int
        var insets: Int
        var insetsX: Int
    }

    private var entries: [Key: Bitmap] = [:]
    // Holds the sources so their identifiers are never reused while cached.
    private var sources: [ObjectIdentifier: Bitmap] = [:]
    private let lock = NSLock()
    private let limit = 768

    /// `image` re-coloured through `ramp` (or as is), resized to `width` x
    /// `height`: nine-sliced when `insets` > 0, otherwise scaled.
    /// `insetsX` defaults to `insets`.
    public func derived(_ image: Bitmap, ramp: Ramp?, width: Int, height: Int, insets: Int = 0, insetsX: Int? = nil) -> Bitmap {
        let insetsX = insetsX ?? insets
        let key = Key(source: ObjectIdentifier(image), ramp: ramp, width: width, height: height, insets: insets, insetsX: insetsX)
        lock.lock()
        if let hit = entries[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        var out = image
        if width != image.width || height != image.height {
            out = insets > 0 || insetsX > 0 ? image.nineSliced(width: width, height: height, insetX: insetsX, insetY: insets)
                : image.scaled(width: width, height: height)
        }
        if let ramp { out = out.colorized(ramp) }

        lock.lock()
        if entries.count >= limit {
            entries.removeAll()
            sources.removeAll()
        }
        entries[key] = out
        sources[key.source] = image
        lock.unlock()
        return out
    }

    public func removeAll() {
        lock.lock()
        entries.removeAll()
        sources.removeAll()
        lock.unlock()
    }
}

extension Canvas {
    /// Draws greyscale art re-coloured through `ramp` with its top-left at
    /// `point`. The colourised bitmap is cached.
    public func draw(_ image: Bitmap, at point: Point, ramp: Ramp, opacity: Double = 1, mode: BlendMode = .normal) {
        let art = ArtCache.shared.derived(image, ramp: ramp, width: image.width, height: image.height)
        draw(art, at: point, opacity: opacity, mode: mode)
    }

    /// Draws art scaled to fill `rect`, optionally re-coloured. Cached per size.
    public func draw(_ image: Bitmap, in rect: Rect, ramp: Ramp?, opacity: Double = 1, mode: BlendMode = .normal) {
        guard !rect.isEmpty else { return }
        let art = ArtCache.shared.derived(image, ramp: ramp, width: rect.w, height: rect.h)
        draw(art, at: Point(rect.x, rect.y), opacity: opacity, mode: mode)
    }

    /// Nine-slice drawing of greyscale art re-coloured through `ramp` (or as
    /// is when nil). The composed frame is cached per size and ramp, so
    /// calling this every frame costs one blit.
    /// `insetsX` (corner width) defaults to `insets` (corner height).
    public func drawNineSlice(_ image: Bitmap, in rect: Rect, insets: Int, insetsX: Int? = nil, ramp: Ramp?, opacity: Double = 1, mode: BlendMode = .normal) {
        guard !rect.isEmpty else { return }
        let art = ArtCache.shared.derived(image, ramp: ramp, width: rect.w, height: rect.h, insets: max(1, insets), insetsX: max(1, insetsX ?? insets))
        draw(art, at: Point(rect.x, rect.y), opacity: opacity, mode: mode)
    }
}
