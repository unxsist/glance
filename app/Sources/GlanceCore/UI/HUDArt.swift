import Foundation

/// Access to the painted HUD art in `Assets/img`. The art is greyscale and is
/// re-coloured per theme and tone through a `Ramp` (see `Colorize.swift`);
/// `img/art.json`, written by `scripts/build-assets.py`, gives each 9-slice
/// frame its corner size and content padding.
///
/// Every HUD function checks `HUD.art` first and falls back to code-drawn
/// chrome when an image is missing, so a fresh checkout without art still
/// renders.
extension HUD {
    /// 9-slice metadata of a frame image: `inset` is the corner size, `pad` the
    /// content padding (left, top, right, bottom) in screen pixels.
    public struct Slice: Sendable, Equatable {
        /// Corner height (and width unless `insetX` differs).
        public var inset: Int
        /// Corner width.
        public var insetX: Int
        public var pad: [Int]

        public init(inset: Int, insetX: Int? = nil, pad: [Int]) {
            self.inset = inset
            self.insetX = insetX ?? inset
            self.pad = pad.count == 4 ? pad : [inset / 2, inset / 2, inset / 2, inset / 2]
        }

        /// The content area inside `rect` once the frame's padding is taken off.
        public func content(of rect: Rect) -> Rect {
            Rect(rect.x + pad[0], rect.y + pad[1], rect.w - pad[0] - pad[2], rect.h - pad[1] - pad[3])
        }
    }

    /// The painted image `name`, or nil when it is not in the assets folder
    /// (callers then draw a code fallback).
    public static func art(_ context: RenderContext, _ name: String) -> Bitmap? {
        let image = context.assets.image(name)
        return image === Assets.missingImage ? nil : image
    }

    /// 9-slice metadata for a frame image, from `img/art.json`.
    public static func slice(_ context: RenderContext, _ name: String) -> Slice {
        ArtManifest.load(context.assets)[name] ?? Slice(inset: 8, pad: [6, 6, 6, 6])
    }

    /// The colour ramp that paints greyscale art in `tone`'s colour.
    public static func ramp(_ tone: Tone, _ theme: Theme) -> Ramp {
        Ramp.neon(tone.color(theme), theme: theme)
    }

    /// Draws the 9-slice frame `name` re-coloured in `tone`, if the art exists.
    /// - Returns: the frame's content rect, or nil when the art is missing.
    @discardableResult
    public static func frame(
        _ canvas: Canvas, _ context: RenderContext, _ name: String, _ rect: Rect,
        tone: Tone = .accent, opacity: Double = 1
    ) -> Rect? {
        guard let image = art(context, name) else { return nil }
        let slice = slice(context, name)
        canvas.drawNineSlice(image, in: rect, insets: slice.inset, insetsX: slice.insetX, ramp: ramp(tone, context.theme), opacity: opacity)
        return slice.content(of: rect)
    }
}

/// `img/art.json`, read once per assets folder.
enum ArtManifest {
    private static var cache: [String: [String: HUD.Slice]] = [:]
    private static let lock = NSLock()

    static func load(_ assets: Assets) -> [String: HUD.Slice] {
        let key = assets.root?.path ?? ""
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        var out: [String: HUD.Slice] = [:]
        if let url = assets.root?.appendingPathComponent("img/art.json"),
           let data = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            for (name, entry) in json {
                guard let inset = entry["inset"] as? Int else { continue }
                out[name] = HUD.Slice(inset: inset, insetX: entry["insetX"] as? Int, pad: entry["pad"] as? [Int] ?? [])
            }
        }
        cache[key] = out
        return out
    }

    /// Forgets the parsed manifest (after a hot reload).
    static func reset() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }
}
