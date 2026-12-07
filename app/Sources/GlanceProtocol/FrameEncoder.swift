import Foundation
import GlanceCore

/// One frame ready for the wire: its DRAW packets and FRAME_END, framed.
public struct EncodedFrame: Sendable {
    public var seq: UInt16
    public var commands: [DrawCommand]
    /// Dirty rectangles the commands cover (before banding).
    public var rects: [Rect]
    /// Every packet of the frame, COBS-framed, FRAME_END last.
    public var bytes: [UInt8]

    /// Seconds the frame needs on the link at 921600 baud.
    public var transferTime: Double { Wire.transferTime(bytes: bytes.count) }
}

/// Turns rendered bitmaps into DRAW packets. Keeps the frame it last
/// produced and sends only what differs from it: changed pixels are grouped
/// into rectangles (16x8 tiles, merged and then trimmed to the exact changed
/// area), each rectangle is cut into bands that fit one packet, and each band
/// goes as RAW565 or RLE565, whichever is smaller.
public final class FrameEncoder {
    public let width: Int
    public let height: Int
    public let maxPayload: Int
    /// Encodings the board supports. RAW565 is always used as a fallback.
    public var allowRLE = true
    /// What the board shows after the last encoded frame, as far as this
    /// encoder knows; nil means unknown, so the next frame is sent in full.
    public private(set) var lastSent: [UInt16]?

    static let tileW = 16
    static let tileH = 8

    public init(width: Int = Wire.width, height: Int = Wire.height, maxPayload: Int = Wire.maxPayload) {
        precondition(width * 2 + 1 + Wire.drawHeader <= maxPayload, "one row must fit in a packet")
        self.width = width
        self.height = height
        self.maxPayload = maxPayload
    }

    /// Forgets the board's contents; the next frame is sent in full. Call
    /// after a lost frame, a reset or anything that may have changed the screen.
    public func invalidate() { lastSent = nil }

    /// DRAW commands that turn the last frame into `bitmap`, and remembers
    /// `bitmap` as sent. Empty when nothing changed.
    public func encode(_ bitmap: Bitmap) -> [DrawCommand] {
        encode(rgb565: Pixels.rgb565(bitmap)).commands
    }

    /// Like `encode(_:)` for a frame that is already RGB565.
    public func encode(rgb565 frame: [UInt16]) -> (commands: [DrawCommand], rects: [Rect]) {
        precondition(frame.count == width * height, "frame size does not match the encoder")
        let rects = FrameEncoder.dirtyRects(old: lastSent, new: frame, width: width, height: height)
        lastSent = frame
        return (rects.flatMap { commands(for: $0, in: frame) }, rects)
    }

    /// The whole frame, framed and ready to write, or nil if nothing changed.
    public func encodeFrame(_ bitmap: Bitmap, seq: UInt16) -> EncodedFrame? {
        let (commands, rects) = encode(rgb565: Pixels.rgb565(bitmap))
        guard !commands.isEmpty else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(commands.reduce(16) { $0 + $1.data.count + 32 })
        for command in commands { Packet.draw(command).encode(into: &bytes) }
        Packet.frameEnd(seq: seq).encode(into: &bytes)
        return EncodedFrame(seq: seq, commands: commands, rects: rects, bytes: bytes)
    }

    /// Bytes on the wire for sending `bitmap` as a full frame (all DRAW
    /// packets plus FRAME_END, with framing). Use it to budget art: at about
    /// 92 KB/s, 46 KB is half a second.
    public static func encodedSize(of bitmap: Bitmap) -> Int {
        let encoder = FrameEncoder(width: bitmap.width, height: bitmap.height)
        return encoder.encodeFrame(bitmap, seq: 0)?.bytes.count ?? 0
    }

    // MARK: - Dirty rectangles

    /// Rectangles covering every pixel that differs between `old` and `new`
    /// (the whole screen if `old` is nil). They never overlap.
    public static func dirtyRects(old: [UInt16]?, new: [UInt16], width: Int, height: Int) -> [Rect] {
        guard let old else { return [Rect(0, 0, width, height)] }
        let tilesX = (width + tileW - 1) / tileW, tilesY = (height + tileH - 1) / tileH
        var dirty = [Bool](repeating: false, count: tilesX * tilesY)
        new.withUnsafeBufferPointer { n in
            old.withUnsafeBufferPointer { o in
                for y in 0..<height {
                    let row = y * width, ty = y / tileH
                    var x = 0
                    while x < width {
                        if n[row + x] != o[row + x] {
                            let tx = x / tileW
                            dirty[ty * tilesX + tx] = true
                            x = (tx + 1) * tileW // rest of this tile row is decided
                        } else {
                            x += 1
                        }
                    }
                }
            }
        }

        // Horizontal runs of dirty tiles per tile row; identical runs on
        // consecutive tile rows merge into one rectangle.
        var open: [Int: (tx0: Int, ty0: Int)] = [:] // keyed by tx1
        var tileRects: [(tx0: Int, tx1: Int, ty0: Int, ty1: Int)] = []
        for ty in 0..<tilesY {
            var runs: [(Int, Int)] = []
            var tx = 0
            while tx < tilesX {
                guard dirty[ty * tilesX + tx] else { tx += 1; continue }
                let start = tx
                while tx < tilesX, dirty[ty * tilesX + tx] { tx += 1 }
                runs.append((start, tx))
            }
            var next: [Int: (tx0: Int, ty0: Int)] = [:]
            for (tx0, tx1) in runs {
                if let o = open[tx1], o.tx0 == tx0 {
                    next[tx1] = o
                    open[tx1] = nil
                } else {
                    next[tx1] = (tx0, ty)
                }
            }
            for (tx1, o) in open { tileRects.append((o.tx0, tx1, o.ty0, ty)) }
            open = next
        }
        for (tx1, o) in open { tileRects.append((o.tx0, tx1, o.ty0, tilesY)) }

        // Trim each to the exact bounding box of changed pixels.
        var rects: [Rect] = []
        for t in tileRects {
            let x0 = t.tx0 * tileW, x1 = min(width, t.tx1 * tileW)
            let y0 = t.ty0 * tileH, y1 = min(height, t.ty1 * tileH)
            var minX = x1, maxX = x0 - 1, minY = y1, maxY = y0 - 1
            for y in y0..<y1 {
                let row = y * width
                for x in x0..<x1 where new[row + x] != old[row + x] {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            if maxX >= minX { rects.append(Rect(minX, minY, maxX - minX + 1, maxY - minY + 1)) }
        }
        rects.sort { ($0.y, $0.x) < ($1.y, $1.x) }
        return rects
    }

    // MARK: - Bands

    /// DRAW commands for one rectangle of `frame`, cut into bands of whole
    /// rows that fit one packet each.
    public func commands(for rect: Rect, in frame: [UInt16]) -> [DrawCommand] {
        let maxData = maxPayload - Wire.drawHeader
        let rawRow = rect.w * 2
        func row(_ y: Int) -> ArraySlice<UInt16> {
            frame[(y * width + rect.x)..<(y * width + rect.x + rect.w)]
        }
        var out: [DrawCommand] = []
        var y = rect.y
        while y < rect.maxY {
            // Grow the band while either form still fits. If only RAW fits,
            // RLE is bigger than a packet and so bigger than RAW: RAW wins.
            var rows = 0, rleBytes = 0
            while y + rows < rect.maxY {
                let size = allowRLE ? Pixels.rleSize(row(y + rows)) : maxData + 1
                if rleBytes + size > maxData && (rows + 1) * rawRow > maxData { break }
                rleBytes += size
                rows += 1
            }
            let rawBytes = rows * rawRow
            var data = [UInt8]()
            let encoding: PixelEncoding
            if rawBytes <= rleBytes {
                encoding = .raw565
                data.reserveCapacity(rawBytes)
                for r in 0..<rows {
                    for v in row(y + r) { data.append(UInt8(v >> 8)); data.append(UInt8(v & 0xFF)) }
                }
            } else {
                encoding = .rle565
                data.reserveCapacity(rleBytes)
                for r in 0..<rows { Pixels.appendRLE(row(y + r), to: &data) }
            }
            out.append(DrawCommand(x: rect.x, y: y, w: rect.w, h: rows, encoding: encoding, data: data))
            y += rows
        }
        return out
    }
}
