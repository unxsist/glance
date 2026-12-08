import Foundation
import GlanceControl
import GlanceCore

/// The image files in a folder, in the order a person would expect
/// (`img2` before `img10`), re-read every few seconds so new files appear.
public final class MediaLibrary {
    public static let extensions: Set<String> = Set(["png", "gif", "qoi", "jpg", "jpeg"]).union(VideoReader.extensions)

    public let directory: URL?
    public private(set) var files: [URL] = []
    private var scannedAt = -Double.infinity
    private let rescanInterval: TimeInterval

    public init(directory: URL?, rescanInterval: TimeInterval = 10) {
        self.directory = directory
        self.rescanInterval = rescanInterval
        rescan()
    }

    /// Supported files in natural order, hidden files skipped.
    public static func list(_ directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { name in
                let ext = (name as NSString).pathExtension.lowercased()
                return !name.hasPrefix(".") && (extensions.contains(ext) || MediaLoader.extraDecoders[ext] != nil)
            }
            .sorted { a, b in
                let order = a.compare(b, options: [.caseInsensitive, .numeric])
                return order == .orderedSame ? a < b : order == .orderedAscending
            }
            .map { directory.appendingPathComponent($0) }
    }

    public func rescan() {
        guard let directory else { return }
        files = MediaLibrary.list(directory)
    }

    /// Rescans if the last scan is older than the interval. Returns true if
    /// the list changed.
    @discardableResult
    public func refresh(at time: TimeInterval) -> Bool {
        guard time - scannedAt >= rescanInterval || time < scannedAt else { return false }
        scannedAt = time
        let before = files
        rescan()
        return files != before
    }
}

/// How a picture fills the screen.
public enum MediaFit: Int, CaseIterable, Sendable {
    /// Whole picture, letterboxed.
    case fit
    /// Fills the screen, edges cropped.
    case fill
    /// Fills the screen, posterised into the theme's colours: cheap on the
    /// link and on purpose a HUD look.
    case holo

    public var label: String {
        switch self {
        case .fit: return "FIT"
        case .fill: return "FILL"
        case .holo: return "HOLO"
        }
    }
}

/// One picture prepared for the screen: frames already scaled (and
/// posterised) to the size they are drawn at.
public struct PreparedMedia {
    public var frames: [Bitmap]
    public var delays: [TimeInterval]
    public var origin: Point
    public var sourceSize: (w: Int, h: Int)
    public var name: String
    /// How much slower than authored an animation plays so it fits the
    /// link budget (1 = as authored).
    public var slowdown: Double = 1

    public var isAnimated: Bool { frames.count > 1 }
    /// Drawn at 1.5 times its size or more: pixel art rather than a photo,
    /// so it is kept pixel-exact on the link.
    public var isPixelArt: Bool { 2 * min(frames[0].width, frames[0].height) >= 3 * max(1, min(sourceSize.w, sourceSize.h)) }
    public var duration: TimeInterval { delays.reduce(0, +) }

    public func frame(at seconds: TimeInterval) -> Bitmap {
        guard frames.count > 1, duration > 0 else { return frames[0] }
        var t = seconds.truncatingRemainder(dividingBy: duration)
        for (i, d) in delays.enumerated() {
            if t < d { return frames[i] }
            t -= d
        }
        return frames[frames.count - 1]
    }
}

public enum MediaError: Error, Equatable {
    case unsupported(String)
    case unreadable
}

/// Loading, scaling and posterising.
public enum MediaLoader {
    /// Decoders for more formats, by lowercase file extension, added by the
    /// host before the engine starts (the Mac app adds JPEG and HEIC through
    /// ImageIO). The built-in PNG, QOI and GIF decoders do not need it.
    public nonisolated(unsafe) static var extraDecoders: [String: (Data) throws -> (frames: [Bitmap], delays: [TimeInterval])] = [:]

    /// Decodes a PNG, QOI, GIF or JPEG file into frames with delays.
    public static func decode(_ url: URL) throws -> (frames: [Bitmap], delays: [TimeInterval]) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw MediaError.unreadable }
        return try decode(data, ext: url.pathExtension.lowercased())
    }

    public static func decode(_ data: Data, ext: String) throws -> (frames: [Bitmap], delays: [TimeInterval]) {
        switch ext {
        case "png": return ([try Bitmap(png: data)], [0])
        case "qoi": return ([try Bitmap(qoi: data)], [0])
        case "gif":
            let gif = try GIFDecoder.decode(data)
            return (gif.frames.map(\.bitmap), gif.frames.map(\.delay))
        case "jpg", "jpeg":
            // The host's decoder (ImageIO on the Mac) when there is one,
            // else the built-in baseline decoder, else ffmpeg (progressive
            // and 4:2:2 files).
            if let decode = extraDecoders[ext] { return try decode(data) }
            if let bitmap = JPEGDecoder.decodeFile([UInt8](data)) { return ([bitmap], [0]) }
            if let bitmap = VideoReader.still(data) { return ([bitmap], [0]) }
            throw MediaError.unsupported(ext)
        default:
            if let decode = extraDecoders[ext] { return try decode(data) }
            throw MediaError.unsupported(ext)
        }
    }

    /// Where a `w` x `h` picture lands on a `screen`-sized display: the
    /// drawn size and offset (negative when filling crops it).
    public static func placement(w: Int, h: Int, in screen: (w: Int, h: Int), fit: MediaFit) -> Rect {
        guard w > 0, h > 0 else { return Rect(0, 0, 0, 0) }
        let sx = Double(screen.w) / Double(w), sy = Double(screen.h) / Double(h)
        let scale = fit == .fit ? min(sx, sy) : max(sx, sy)
        let dw = max(1, Int((Double(w) * scale).rounded())), dh = max(1, Int((Double(h) * scale).rounded()))
        return Rect((screen.w - dw) / 2, (screen.h - dh) / 2, dw, dh)
    }

    /// Scales frames for the screen and, for `.holo`, posterises them.
    public static func prepare(
        frames: [Bitmap], delays: [TimeInterval], name: String, fit: MediaFit, theme: Theme,
        screen: (w: Int, h: Int) = (Display.width, Display.height)
    ) -> PreparedMedia {
        let first = frames[0]
        let place = placement(w: first.width, h: first.height, in: screen, fit: fit)
        // Only the visible part is kept: crop to the screen when filling.
        let visible = place.intersection(Rect(0, 0, screen.w, screen.h))
        let scaled: [Bitmap] = frames.map { frame in
            var b = frame.scaled(width: place.w, height: place.h)
            if visible != place { b = b.cropped(Rect(visible.x - place.x, visible.y - place.y, visible.w, visible.h)) }
            return fit == .holo ? Poster.holo(b, theme: theme) : b
        }
        var media = PreparedMedia(frames: scaled, delays: delays, origin: Point(visible.x, visible.y), sourceSize: (first.width, first.height), name: name)
        if scaled.count > 1 {
            media.slowdown = linkSlowdown(frames: scaled, delays: delays, budget: linkBudget, jpeg: jpegLink && fit != .holo && !media.isPixelArt)
            media.delays = delays.map { $0 * media.slowdown }
        }
        return media
    }

    /// Bytes per second an animation may use on the serial link.
    public static var linkBudget = 30_000.0

    /// Boards take photographic updates as JPEG (firmware 0.2 and later), so
    /// animations are priced at what that costs. Off, they are priced exact.
    public nonisolated(unsafe) static var jpegLink = true

    /// Estimated bytes to update the board from frame `a` to frame `b`:
    /// for each row, the span between the first and last changed pixel,
    /// coded as runs (3 bytes) and literals (2 bytes a pixel), as the
    /// frame encoder roughly does.
    /// With `jpeg`, the changed area is priced as the frame encoder's JPEG
    /// when that is less than half the exact cost, as the encoder decides.
    public static func updateCost(from a: Bitmap, to b: Bitmap, jpeg: Bool = false) -> Int {
        guard a.width == b.width, a.height == b.height else { return b.width * b.height * 2 }
        var bytes = 0
        let w = b.width
        var top = Int.max, bottom = -1, left = Int.max, right = -1
        for y in 0..<b.height {
            let row = y * w
            var lo = -1, hi = -1
            for x in 0..<w where a.pixels[row + x] != b.pixels[row + x] {
                if lo < 0 { lo = x }
                hi = x
            }
            guard lo >= 0 else { continue }
            top = min(top, y); bottom = y; left = min(left, lo); right = max(right, hi)
            var x = lo
            while x <= hi {
                var run = 1
                while x + run <= hi, b.pixels[row + x + run] == b.pixels[row + x] { run += 1 }
                bytes += run >= 3 ? 3 : 2 * run
                x += run
            }
            bytes += 8  // per-band overhead
        }
        guard jpeg, bottom >= 0 else { return bytes }
        // The encoder works in 16x16 tiles.
        let x0 = left / 16 * 16, y0 = top / 16 * 16
        let rect = Rect(x0, y0, min(w, (right / 16 + 1) * 16) - x0, min(b.height, (bottom / 16 + 1) * 16) - y0)
        let c = JPEGEncoder.transform(pixels: b.pixels, stride: w, rect: rect, mode: .subsampled, lumaQuality: 70, chromaQuality: 70)
        let lossy = JPEGEncoder.scan(c).count + 16 * (rect.w * rect.h / JPEG.maxWirePixels + 1)
        return lossy * 2 <= bytes ? lossy : bytes
    }

    /// The factor (1 or more) to stretch an animation's delays by so one
    /// loop's updates fit `budget` bytes per second.
    public static func linkSlowdown(frames: [Bitmap], delays: [TimeInterval], budget: Double, jpeg: Bool = false) -> Double {
        guard frames.count > 1, budget > 0 else { return 1 }
        var bytes = 0
        for i in 0..<frames.count {
            bytes += updateCost(from: frames[(i + frames.count - 1) % frames.count], to: frames[i], jpeg: jpeg)
        }
        let duration = delays.reduce(0, +)
        guard duration > 0 else { return 1 }
        let rate = Double(bytes) / duration
        return max(1, rate / budget)
    }
}

/// The posterised "holo" look: luminance quantised into a few bands, each
/// a flat theme colour, after a small median filter that removes speckle.
/// Long runs of equal pixels are what make a frame cheap on the link.
public enum Poster {
    public static let levels = 5

    /// Theme colours for the bands, dark to light.
    public static func palette(_ theme: Theme) -> [Color] {
        [
            theme.background,
            theme.panel.mixed(with: theme.accent, 0.18),
            theme.accent.mixed(with: theme.background, 0.62),
            theme.accent,
            theme.accent.mixed(with: .white, 0.7),
        ]
    }

    /// BT.601 luma of one pixel, alpha over black.
    @inline(__always)
    static func luma(_ p: UInt32) -> Int {
        let a = Int(p & 0xFF)
        let r = Int(p >> 24) * a / 255, g = Int((p >> 16) & 0xFF) * a / 255, b = Int((p >> 8) & 0xFF) * a / 255
        return (299 * r + 587 * g + 114 * b) / 1000
    }

    /// Share of the picture each band starts at, darkest first. Bands are
    /// cut at these luminance quantiles, so a dark photo still uses the
    /// whole ramp, and the brightest band stays a highlight.
    static let quantiles: [Double] = [0.28, 0.52, 0.74, 0.91]

    /// Luminance thresholds splitting `lumas` at `quantiles`.
    static func thresholds(_ lumas: [UInt8]) -> [Int] {
        var histogram = [Int](repeating: 0, count: 256)
        for l in lumas { histogram[Int(l)] += 1 }
        var result: [Int] = []
        var acc = 0, q = 0
        for level in 0..<256 {
            acc += histogram[level]
            while q < quantiles.count, Double(acc) >= quantiles[q] * Double(lumas.count) {
                result.append(level + 1)
                q += 1
            }
        }
        while result.count < quantiles.count { result.append(256) }
        return result
    }

    public static func holo(_ image: Bitmap, theme: Theme) -> Bitmap {
        let w = image.width, h = image.height
        let lumas = image.pixels.map { UInt8(luma($0)) }
        let cuts = thresholds(lumas)
        var bands = lumas.map { l -> UInt8 in
            var b = 0
            while b < cuts.count, Int(l) >= cuts[b] { b += 1 }
            return UInt8(b)
        }
        bands = median3(bands, w: w, h: h)
        let colors = palette(theme).map(\.packed)
        let out = Bitmap(width: w, height: h)
        for i in 0..<bands.count { out.pixels[i] = colors[Int(bands[i])] | 0xFF }
        // Every third row slightly darker: a scanline texture that keeps each
        // row a long run, so it costs almost nothing.
        let shade = theme.background
        for y in stride(from: 2, to: h, by: 3) {
            for x in 0..<w {
                let i = y * w + x
                out.pixels[i] = Color(packed: out.pixels[i]).mixed(with: shade, 0.3).packed | 0xFF
            }
        }
        return out
    }

    /// 3x3 median of small integers (edges use the nearest pixel).
    static func median3(_ v: [UInt8], w: Int, h: Int) -> [UInt8] {
        guard w > 2, h > 2 else { return v }
        var out = v
        var counts = [Int](repeating: 0, count: 256)
        for y in 0..<h {
            for x in 0..<w {
                var seen: [UInt8] = []
                seen.reserveCapacity(9)
                for dy in -1...1 {
                    let yy = min(h - 1, max(0, y + dy))
                    for dx in -1...1 {
                        let xx = min(w - 1, max(0, x + dx))
                        let value = v[yy * w + xx]
                        counts[Int(value)] += 1
                        seen.append(value)
                    }
                }
                var acc = 0
                var m: UInt8 = 0
                for b in 0..<levels {
                    acc += counts[b]
                    if acc >= 5 { m = UInt8(b); break }
                }
                out[y * w + x] = m
                for value in seen { counts[Int(value)] = 0 }
            }
        }
        return out
    }
}
