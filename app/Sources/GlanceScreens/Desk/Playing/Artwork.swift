import Foundation
import GlanceCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Cover art: fetched from whatever URL the player gives (`file://`,
/// `http(s)://`, `data:`), decoded, cropped square, and drawn either in
/// full colour or as a duotone in the theme's colours.
public enum Artwork {
    /// Side of the square kept in memory; the page shows it at about 108 px.
    public static let size = 128
    /// Covers larger than this are not fetched.
    static let maxBytes = 8 << 20

    /// Loads and decodes a cover, or nil.
    public static func load(_ url: String, runner: HostRunner = HostProcess()) async -> Bitmap? {
        guard let data = await fetch(url) else { return nil }
        guard let image = await decode(data, runner: runner) else { return nil }
        return square(image, side: size)
    }

    static func fetch(_ url: String) async -> Data? {
        if url.hasPrefix("data:") {
            guard let comma = url.firstIndex(of: ",") else { return nil }
            let header = url[..<comma], payload = String(url[url.index(after: comma)...])
            if header.hasSuffix(";base64") { return Data(base64Encoded: payload, options: .ignoreUnknownCharacters) }
            return payload.removingPercentEncoding.map { Data($0.utf8) }
        }
        guard let u = URL(string: url) else { return nil }
        if u.isFileURL {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
                  ((attrs[.size] as? NSNumber)?.intValue ?? 0) <= maxBytes else { return nil }
            return try? Data(contentsOf: u)
        }
        guard let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        var request = URLRequest(url: u, timeoutInterval: 6)
        request.setValue("Glance", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              data.count <= maxBytes else { return nil }
        return data
    }

    enum Format: String { case png, jpeg = "jpg", gif, qoi, webp }

    static func sniff(_ data: Data) -> Format? {
        let b = [UInt8](data.prefix(12))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return .png }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return .gif }
        if b.starts(with: [0x71, 0x6F, 0x69, 0x66]) { return .qoi }
        if b.count >= 12, b[0...3] == [0x52, 0x49, 0x46, 0x46], b[8...11] == [0x57, 0x45, 0x42, 0x50] { return .webp }
        return nil
    }

    /// PNG, GIF and QOI are decoded here; JPEG and WebP by the host's
    /// decoder when one is registered (the Mac app registers ImageIO),
    /// else, on Linux, by `djpeg`, `magick` or `ffmpeg` if installed.
    static func decode(_ data: Data, runner: HostRunner) async -> Bitmap? {
        guard let format = sniff(data) else { return nil }
        if let decoded = try? MediaLoader.decode(data, ext: format.rawValue), let first = decoded.frames.first { return first }
        return await convert(data, format: format, runner: runner)
    }

    /// Converts through a command-line tool into PNG or PPM, which are read here.
    static func convert(_ data: Data, format: Format, runner: HostRunner) async -> Bitmap? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-art-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.\(format.rawValue)")
        guard (try? data.write(to: input)) != nil else { return nil }
        let png = dir.appendingPathComponent("out.png"), ppm = dir.appendingPathComponent("out.ppm")
        var attempts: [(HostCommand, URL)] = []
        if format == .jpeg { attempts.append((HostCommand("djpeg", ["-pnm", "-outfile", ppm.path, input.path]), ppm)) }
        attempts.append((HostCommand("magick", [input.path, "-resize", "256x256>", png.path]), png))
        attempts.append((HostCommand("ffmpeg", ["-loglevel", "error", "-y", "-i", input.path, "-vf", "scale='min(256,iw)':-1", png.path]), png))
        for (command, output) in attempts where HostSearchPath.find(command.executable) != nil {
            let r = await runner.run(command, timeout: 8)
            guard r.succeeded, let bytes = try? Data(contentsOf: output) else { continue }
            if output == ppm, let image = ppmImage(bytes) { return image }
            if output == png, let image = try? Bitmap(png: bytes) { return image }
        }
        return nil
    }

    /// Binary PPM (P6, 8-bit), as `djpeg -pnm` writes it. Greyscale JPEGs
    /// come out as PGM (P5).
    static func ppmImage(_ data: Data) -> Bitmap? {
        let bytes = [UInt8](data)
        var i = 0
        func token() -> Int? {
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "#") {
                    while i < bytes.count, bytes[i] != 0x0A { i += 1 }
                } else if bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 {
                    i += 1
                } else { break }
            }
            var n = 0, digits = 0
            while i < bytes.count, bytes[i] >= 0x30, bytes[i] <= 0x39 {
                n = n * 10 + Int(bytes[i] - 0x30)
                i += 1
                digits += 1
            }
            return digits > 0 ? n : nil
        }
        guard bytes.count > 2, bytes[0] == UInt8(ascii: "P"), bytes[1] == UInt8(ascii: "6") || bytes[1] == UInt8(ascii: "5") else { return nil }
        let channels = bytes[1] == UInt8(ascii: "6") ? 3 : 1
        i = 2
        guard let w = token(), let h = token(), let maxValue = token(), w > 0, h > 0, maxValue == 255 else { return nil }
        i += 1  // the single whitespace after the header
        guard bytes.count - i >= w * h * channels else { return nil }
        var pixels = [UInt32](repeating: 0, count: w * h)
        for p in 0..<(w * h) {
            let o = i + p * channels
            let r = UInt32(bytes[o]), g = UInt32(bytes[o + (channels == 3 ? 1 : 0)]), b = UInt32(bytes[o + (channels == 3 ? 2 : 0)])
            pixels[p] = r << 24 | g << 16 | b << 8 | 0xFF
        }
        return Bitmap(width: w, height: h, pixels: pixels)
    }

    /// Centre crop to a square, scaled to `side`.
    public static func square(_ image: Bitmap, side: Int) -> Bitmap {
        let s = min(image.width, image.height)
        let cropped = image.width == image.height ? image : image.cropped(Rect((image.width - s) / 2, (image.height - s) / 2, s, s))
        return cropped.width == side ? cropped : cropped.scaled(width: side, height: side)
    }

    // MARK: Looks

    /// The duotone treatment: luminance cut into bands at quantiles (so a
    /// dark cover still spans the whole ramp), each a flat colour from deep
    /// `accent2` shadows to `accent` highlights, median-filtered for long
    /// runs and given the holo scanline. Costs a fraction of full colour on
    /// the link and sits in the HUD as if it were painted for it.
    public static func duotone(_ image: Bitmap, theme: Theme, dimmed: Bool = false) -> Bitmap {
        let w = image.width, h = image.height
        let lumas = image.pixels.map { UInt8(Poster.luma($0)) }
        let cuts = Poster.thresholds(lumas)
        var bands = lumas.map { l -> UInt8 in
            var b = 0
            while b < cuts.count, Int(l) >= cuts[b] { b += 1 }
            return UInt8(b)
        }
        bands = Poster.median3(bands, w: w, h: h)
        var colors = ramp(theme)
        if dimmed { colors = colors.map { $0.mixed(with: theme.background, 0.55) } }
        let packed = colors.map { $0.packed | 0xFF }
        let shade = colors.map { $0.mixed(with: theme.background, 0.28).packed | 0xFF }
        let out = Bitmap(width: w, height: h)
        for y in 0..<h {
            let scan = y % 3 == 2
            for x in 0..<w {
                let i = y * w + x
                out.pixels[i] = scan ? shade[Int(bands[i])] : packed[Int(bands[i])]
            }
        }
        return out
    }

    /// Five bands, dark to light.
    static func ramp(_ theme: Theme) -> [Color] {
        [
            theme.background.mixed(with: theme.accent2, 0.12),
            theme.background.mixed(with: theme.accent2, 0.42),
            theme.accent2.mixed(with: theme.accent, 0.45).mixed(with: theme.background, 0.25),
            theme.accent,
            theme.accent.mixed(with: .white, 0.65),
        ]
    }

    /// Full colour, slightly darkened when paused so the page reads as idle.
    public static func color(_ image: Bitmap, theme: Theme, dimmed: Bool) -> Bitmap {
        guard dimmed else { return image }
        let out = image.copy()
        for i in 0..<out.pixels.count {
            out.pixels[i] = Color(packed: out.pixels[i]).mixed(with: theme.background, 0.5).packed | 0xFF
        }
        return out
    }
}
