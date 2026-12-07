#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import GlanceCore
import GlanceScreens
import ImageIO

/// JPEG, HEIC and the other formats macOS reads, for the media page.
enum ImageDecoders {
    static let extensions = ["jpg", "jpeg", "heic", "heif", "webp", "tif", "tiff", "bmp"]

    static func register() {
        for ext in extensions {
            MediaLoader.extraDecoders[ext] = { data in ([try decode(data)], [0]) }
        }
    }

    /// Decodes the first image, already shrunk to at most 1280 px on its
    /// long side (the page shows it at 320x240) and turned the right way up.
    static func decode(_ data: Data) throws -> Bitmap {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw MediaError.unreadable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1280,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw MediaError.unreadable }
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw MediaError.unreadable }
        var pixels = [UInt32](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = UInt32(bytes[i * 4]), g = UInt32(bytes[i * 4 + 1]), b = UInt32(bytes[i * 4 + 2]), a = UInt32(bytes[i * 4 + 3])
            // Straight alpha, as Bitmap keeps it.
            let un = { (c: UInt32) -> UInt32 in a == 0 ? 0 : min(255, c * 255 / a) }
            pixels[i] = un(r) << 24 | un(g) << 16 | un(b) << 8 | a
        }
        return Bitmap(width: w, height: h, pixels: pixels)
    }
}
#endif
