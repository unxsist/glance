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
    /// Bytes of the frame that are JPEG DRAWs (with framing).
    public var lossyBytes = 0
    /// A frame that only sharpens pictures already on the screen.
    public var isRefinement = false

    /// Seconds the frame needs on the link at 921600 baud.
    public var transferTime: Double { Wire.transferTime(bytes: bytes.count) }
}

/// Turns rendered bitmaps into DRAW packets. Keeps the frame it last
/// produced and sends only what differs from it: changed pixels are grouped
/// into rectangles (16x8 tiles, merged and then trimmed to the exact changed
/// area), each rectangle is cut into bands that fit one packet, and each band
/// goes as RAW565 or RLE565, whichever is smaller.
///
/// With `allowDeflate` (firmware 0.4+), a rectangle is also compressed with
/// DEFLATE (`Deflater`: zlib level 9, 4 KB window), cut into bands of whole
/// rows whose streams each fit one packet, and every band goes in whichever
/// form is smaller on the wire. A full page is about a third of its RLE
/// size that way; a diff of a few pixels stays RLE.
///
/// With `allowJPEG`, photographic regions go as JPEG instead (see
/// `LossySettings` and docs/protocol.md, section 4): 16x16 tiles at least
/// half inside a `Bitmap.photoRegions` hint, or that look like a photo by
/// themselves in a connected area of at least `minTiles`, whose JPEG is
/// much smaller than the lossless form. Everything else stays exact. Lossy
/// tiles are remembered: when one changes again it is resent whole, and
/// `refinementFrame` sharpens the ones that have stopped changing.
public final class FrameEncoder {
    /// How lossy coding is chosen and paced.
    public struct LossySettings: Sendable {
        /// JPEG quality for content that is changing; `noteDelivered` moves
        /// it between `minQuality` and `maxQuality` to hold `targetFPS`.
        public var quality = 70
        public var minQuality = 30
        public var maxQuality = 85
        /// Quality a picture is resent at once it stops changing.
        public var refineQuality = 90
        /// Seconds a lossy tile must stay unchanged before it is refined.
        public var refineDelay = 0.4
        /// Refinement frames are kept about this small so touches and
        /// animation are not held up behind them.
        public var refineBudget = 14_000
        /// Frames per second moving pictures aim for, link permitting.
        public var targetFPS = 10.0
        public var mode: JPEG.Mode = .subsampled
        /// A region goes as JPEG only if that costs at most this share of
        /// sending it exactly.
        public var maxShareOfLossless = 0.5
        /// Smallest connected photographic area, in 16x16 tiles: small art
        /// (icons, portraits) stays exact.
        public var minTiles = 24
        /// A 16x16 tile counts as photographic with at least this many
        /// distinct RGB565 colours...
        public var minDistinctColors = 64
        /// ...and at least this many of its 240 horizontal neighbours differing.
        public var minEdges = 150
        public init() {}
    }

    /// Byte counters, for tools and tests.
    public struct Stats: Sendable, Equatable {
        public var frames = 0
        public var jpegDraws = 0
        public var losslessDraws = 0
        public var jpegBytes = 0
        public var losslessBytes = 0
        /// The DEFLATE565 part of the lossless draws and bytes.
        public var deflateDraws = 0
        public var deflateBytes = 0
        public var refinements = 0
    }

    public let width: Int
    public let height: Int
    public let maxPayload: Int
    /// Encodings the board supports. RAW565 is always used as a fallback.
    public var allowRLE = true
    /// Photographic regions may go as JPEG (the board supports it).
    public var allowJPEG = false
    /// Exact rectangles may go as DEFLATE565 (the board supports it).
    public var allowDeflate = false
    /// What inflating costs the board, in bytes of line time: DEFLATE565 is
    /// chosen for a rectangle or band only when it is smaller than the
    /// run-length form by more than `fixed + perPixel * pixels`. Zero (the
    /// default) picks whatever is smaller on the wire. A session sets it
    /// from the board's firmware and the line rate (`DeflateCost`), so that
    /// a few pixels are not sent as a stream the board spends longer
    /// setting up for than the bytes it saves take to arrive.
    public var deflateHandicap: (fixed: Double, perPixel: Double) = (0, 0)
    public var lossy = LossySettings()
    /// What the board shows after the last encoded frame, as far as this
    /// encoder knows (the source pixels: lossy tiles show an approximation
    /// of them); nil means unknown, so the next frame is sent in full.
    public private(set) var lastSent: [UInt16]?
    /// Per 16x16 tile, row by row: the JPEG quality the board's copy was
    /// last sent at, 0 when it is exact.
    public private(set) var tileQuality: [UInt8]
    public private(set) var stats = Stats()
    /// Bytes per second the link delivered lately (from `noteDelivered`).
    public private(set) var linkRate: Double?

    private var lastSource: [UInt32]?
    private var tileChangedAt: [Double]
    /// zlib's state, made on first use and kept.
    private lazy var deflater = Deflater()

    static let tileW = 16
    static let tileH = 8
    static let photoTile = 16

    var tilesX: Int { (width + FrameEncoder.photoTile - 1) / FrameEncoder.photoTile }
    var tilesY: Int { (height + FrameEncoder.photoTile - 1) / FrameEncoder.photoTile }

    public init(width: Int = Wire.width, height: Int = Wire.height, maxPayload: Int = Wire.maxPayload) {
        precondition(width * 2 + 1 + Wire.drawHeader <= maxPayload, "one row must fit in a packet")
        self.width = width
        self.height = height
        self.maxPayload = maxPayload
        let tiles = ((width + 15) / 16) * ((height + 15) / 16)
        tileQuality = [UInt8](repeating: 0, count: tiles)
        tileChangedAt = [Double](repeating: 0, count: tiles)
    }

    /// Forgets the board's contents; the next frame is sent in full. Call
    /// after a lost frame, a reset or anything that may have changed the screen.
    public func invalidate() {
        lastSent = nil
        lastSource = nil
        for i in tileQuality.indices { tileQuality[i] = 0 }
    }

    /// DRAW commands that turn the last frame into `bitmap`, and remembers
    /// `bitmap` as sent. Empty when nothing changed.
    public func encode(_ bitmap: Bitmap) -> [DrawCommand] {
        encode(rgb565: Pixels.rgb565(bitmap), source: bitmap.pixels, photoRegions: bitmap.photoRegions).commands
    }

    /// Like `encode(_:)` for a frame that is already RGB565. `source`, the
    /// same frame in 8-bit RGBA, gives JPEG regions their full colour;
    /// without it they are coded from the RGB565 values. `time` (seconds,
    /// any monotonic clock) dates changes for `refinementFrame`.
    /// `photoRegions` are areas known to hold photographs or video
    /// (`Bitmap.photoRegions`).
    public func encode(rgb565 frame: [UInt16], source: [UInt32]? = nil, photoRegions: [Rect] = [], time: Double = 0) -> (commands: [DrawCommand], rects: [Rect]) {
        let r = encodeDetailed(frame, source: source, hints: photoRegions, time: time)
        return (r.commands, r.rects)
    }

    /// The whole frame, framed and ready to write, or nil if nothing changed.
    /// `before` are packets to send ahead of the frame's DRAWs (a SCROLL);
    /// they travel only with a frame that has something to draw.
    public func encodeFrame(_ bitmap: Bitmap, seq: UInt16, time: Double = 0, before: [Packet] = []) -> EncodedFrame? {
        let r = encodeDetailed(Pixels.rgb565(bitmap), source: bitmap.pixels, hints: bitmap.photoRegions, time: time)
        return r.commands.isEmpty ? nil : frame(r.commands, rects: r.rects, seq: seq, before: before)
    }

    /// Bytes on the wire for sending `bitmap` as a full frame (all DRAW
    /// packets plus FRAME_END, with framing). Use it to budget art: at about
    /// 92 KB/s, 46 KB is half a second. `jpeg` and `deflate` price it as a
    /// board with those encodings gets it (firmware 0.2 and 0.4).
    public static func encodedSize(of bitmap: Bitmap, jpeg: Bool = false, deflate: Bool = false) -> Int {
        let encoder = FrameEncoder(width: bitmap.width, height: bitmap.height)
        encoder.allowJPEG = jpeg
        encoder.allowDeflate = deflate
        return encoder.encodeFrame(bitmap, seq: 0)?.bytes.count ?? 0
    }

    /// Forgets the board's contents and takes `bitmap` to be what it shows
    /// now, exactly: the picture got there another way (a page slide wrote
    /// it strip by strip). The next frame is diffed against it.
    public func adopt(_ bitmap: Bitmap) {
        precondition(bitmap.width == width && bitmap.height == height, "frame size does not match the encoder")
        lastSent = Pixels.rgb565(bitmap)
        lastSource = bitmap.pixels
        for i in tileQuality.indices { tileQuality[i] = 0 }
    }

    /// Frames `commands` and FRAME_END, with `before` ahead of the DRAWs and
    /// `after` between them and FRAME_END (SCROLL travels that way). Nil
    /// when there is nothing to send.
    func frame(_ commands: [DrawCommand], rects: [Rect], seq: UInt16, refinement: Bool = false,
               before: [Packet] = [], after: [Packet] = []) -> EncodedFrame? {
        guard !commands.isEmpty || !before.isEmpty || !after.isEmpty else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(commands.reduce(32) { $0 + $1.data.count + 32 })
        for packet in before { packet.encode(into: &bytes) }
        var lossyBytes = 0
        for command in commands {
            let before = bytes.count
            Packet.draw(command).encode(into: &bytes)
            if command.encoding == .jpeg {
                lossyBytes += bytes.count - before
                stats.jpegBytes += bytes.count - before
                stats.jpegDraws += 1
            } else {
                stats.losslessBytes += bytes.count - before
                stats.losslessDraws += 1
                if command.encoding == .deflate565 {
                    stats.deflateBytes += bytes.count - before
                    stats.deflateDraws += 1
                }
            }
        }
        for packet in after { packet.encode(into: &bytes) }
        Packet.frameEnd(seq: seq).encode(into: &bytes)
        stats.frames += 1
        if refinement { stats.refinements += 1 }
        return EncodedFrame(seq: seq, commands: commands, rects: rects, bytes: bytes, lossyBytes: lossyBytes, isRefinement: refinement)
    }

    // MARK: - Choosing per region

    private func encodeDetailed(_ frame: [UInt16], source: [UInt32]?, hints: [Rect], time: Double) -> (commands: [DrawCommand], rects: [Rect]) {
        precondition(frame.count == width * height, "frame size does not match the encoder")
        precondition(source == nil || source!.count == frame.count, "source size does not match the encoder")
        let old = lastSent
        let t8x = (width + FrameEncoder.tileW - 1) / FrameEncoder.tileW
        let t8y = (height + FrameEncoder.tileH - 1) / FrameEncoder.tileH
        let dirty8 = FrameEncoder.dirtyTiles(old: old, new: frame, width: width, height: height)
        defer {
            lastSent = frame
            lastSource = source
        }
        guard dirty8.contains(true) else { return ([], []) }

        // 16x16 tiles that changed at all.
        let tx = tilesX, ty = tilesY
        var dirty16 = [Bool](repeating: false, count: tx * ty)
        for y in 0..<t8y {
            for x in 0..<t8x where dirty8[y * t8x + x] {
                let t = (y / 2) * tx + x
                dirty16[t] = true
                tileChangedAt[t] = time
            }
        }

        var commands: [DrawCommand] = []
        var jpegTiles = [Bool](repeating: false, count: tx * ty)
        if allowJPEG {
            let photo = FrameEncoder.bigAreas(photoTiles(frame), tx: tx, ty: ty, minTiles: lossy.minTiles)
            let hinted = hintedTiles(hints)
            let candidates = (0..<(tx * ty)).map { (photo[$0] || hinted[$0]) && dirty16[$0] }
            for r in FrameEncoder.mergeRuns(candidates, tx: tx, ty: ty) {
                let rect = Rect(r.x * 16, r.y * 16, min(width, (r.x + r.w) * 16) - r.x * 16, min(height, (r.y + r.h) * 16) - r.y * 16)
                guard let jpeg = jpegCommands(rect, frame: frame, source: source, quality: lossy.quality) else { continue }
                let exact = losslessSize(rect, frame: frame)
                guard Double(jpeg.bytes) <= lossy.maxShareOfLossless * Double(exact) else { continue }
                commands += jpeg.commands
                for y in r.y..<(r.y + r.h) {
                    for x in r.x..<(r.x + r.w) {
                        jpegTiles[y * tx + x] = true
                        tileQuality[y * tx + x] = UInt8(lossy.quality)
                    }
                }
            }
        }

        // Everything else exactly. A lossy tile that changed is resent
        // whole: the board shows an approximation of its old pixels, so
        // "unchanged" pixels in it may not be right for the new picture.
        var mask = [Bool](repeating: false, count: t8x * t8y)
        var wholeTile = [Bool](repeating: false, count: t8x * t8y)
        var anyLossy = false
        for y in 0..<t8y {
            for x in 0..<t8x {
                let t = (y / 2) * tx + x
                guard !jpegTiles[t] else { continue }
                let lossyTile = tileQuality[t] != 0 && dirty16[t]
                mask[y * t8x + x] = dirty8[y * t8x + x] || lossyTile
                wholeTile[y * t8x + x] = lossyTile
                anyLossy = anyLossy || lossyTile
            }
        }
        var rects: [Rect]
        if old == nil && !jpegTiles.contains(true) {
            rects = [Rect(0, 0, width, height)]
        } else {
            rects = FrameEncoder.rects(mask: mask, whole: anyLossy ? wholeTile : nil, old: old, new: frame, width: width, height: height)
        }
        for rect in rects { commands += self.commands(for: rect, in: frame) }
        // Lossy tiles that are now entirely covered by exact pixels are exact.
        for y in 0..<t8y {
            for x in 0..<t8x where wholeTile[y * t8x + x] { tileQuality[(y / 2) * tx + x] = 0 }
        }
        let jpegRects = commands.filter { $0.encoding == .jpeg }.map(\.rect)
        return (commands, (rects + jpegRects).sorted { ($0.y, $0.x) < ($1.y, $1.x) })
    }

    // MARK: - Refinement and pacing

    /// Once lossy pictures stop changing, a frame that resends them at
    /// `refineQuality` (or exactly, when that is cheap), within
    /// `refineBudget` bytes; nil when there is nothing to sharpen. Call when
    /// no new frame is waiting.
    public func refinementFrame(seq: UInt16, time: Double) -> EncodedFrame? {
        guard allowJPEG, let frame = lastSent else { return nil }
        let tx = tilesX, ty = tilesY
        let target = UInt8(lossy.refineQuality)
        let due = (0..<(tx * ty)).map { tileQuality[$0] != 0 && tileQuality[$0] < target && time - tileChangedAt[$0] >= lossy.refineDelay }
        guard due.contains(true) else { return nil }
        var commands: [DrawCommand] = []
        var rects: [Rect] = []
        var spent = 0
        // Band by band from the top, so a big picture sharpens in strips.
        for r in FrameEncoder.mergeRuns(due, tx: tx, ty: ty) {
            var y = r.y
            while y < r.y + r.h {
                if spent >= lossy.refineBudget { break }
                let rows = min(r.y + r.h - y, max(1, 3 * 20 / max(1, r.w)))
                let rect = Rect(r.x * 16, y * 16, min(width, (r.x + r.w) * 16) - r.x * 16, min(height, (y + rows) * 16) - y * 16)
                let exact = losslessSize(rect, frame: frame)
                let jpeg = jpegCommands(rect, frame: frame, source: lastSource, quality: lossy.refineQuality)
                let quality: UInt8
                if let jpeg, Double(jpeg.bytes) <= lossy.maxShareOfLossless * Double(exact) {
                    commands += jpeg.commands
                    spent += jpeg.bytes
                    quality = target
                } else {
                    commands += self.commands(for: rect, in: frame)
                    spent += exact
                    quality = 0
                }
                rects.append(rect)
                for yy in y..<(y + rows) { for x in r.x..<(r.x + r.w) { tileQuality[yy * tx + x] = quality } }
                y += rows
            }
        }
        return self.frame(commands, rects: rects, seq: seq, refinement: true)
    }

    /// Tells the encoder a frame was acknowledged `seconds` after it was
    /// written, so lossy quality can follow what the link actually carries:
    /// moving pictures aim for `targetFPS`, trading quality for frame rate
    /// down to `minQuality` and back up to `maxQuality`.
    public func noteDelivered(_ frame: EncodedFrame, seconds: Double) {
        guard seconds > 0.001, frame.bytes.count > 1000 else { return }
        let rate = Double(frame.bytes.count) / seconds
        linkRate = linkRate.map { $0 * 0.7 + rate * 0.3 } ?? rate
        guard frame.lossyBytes > 0, !frame.isRefinement, let linkRate else { return }
        let target = linkRate / lossy.targetFPS
        let ratio = Double(frame.bytes.count) / target
        var q = lossy.quality
        if ratio > 1.1 {
            q -= min(15, max(2, Int((8 * log2(ratio)).rounded(.up))))
        } else if ratio < 0.75 {
            q += ratio < 0.5 ? 5 : 2
        }
        lossy.quality = max(lossy.minQuality, min(lossy.maxQuality, q))
    }

    // MARK: - Photographic tiles

    /// Per 16x16 tile: whether it looks like a photograph (many distinct
    /// colours and few runs) rather than flat UI.
    public func photoTiles(_ frame: [UInt16]) -> [Bool] {
        let tx = tilesX, ty = tilesY
        var out = [Bool](repeating: false, count: tx * ty)
        var seen = [UInt16](repeating: 0, count: 1024)
        var seenGen = [UInt32](repeating: 0, count: 1024)
        var gen: UInt32 = 0
        frame.withUnsafeBufferPointer { px in
            for ty0 in 0..<ty {
                for tx0 in 0..<tx {
                    gen &+= 1
                    var distinct = 0, edges = 0
                    let x0 = tx0 * 16, y0 = ty0 * 16
                    let x1 = min(width, x0 + 16), y1 = min(height, y0 + 16)
                    for y in y0..<y1 {
                        let row = y * width
                        for x in x0..<x1 {
                            let v = px[row + x]
                            if x > x0, v != px[row + x - 1] { edges += 1 }
                            var h = Int((UInt32(v) &* 2_654_435_761) >> 22)
                            while true {
                                if seenGen[h] != gen {
                                    seenGen[h] = gen
                                    seen[h] = v
                                    distinct += 1
                                    break
                                }
                                if seen[h] == v { break }
                                h = (h + 1) & 1023
                            }
                        }
                    }
                    // Scaled for partial tiles at the screen edge.
                    let area = (x1 - x0) * (y1 - y0)
                    let horizontal = (x1 - x0 - 1) * (y1 - y0)
                    out[ty0 * tx + tx0] = distinct * 256 >= lossy.minDistinctColors * area
                        && edges * 240 >= lossy.minEdges * max(1, horizontal)
                }
            }
        }
        return out
    }

    /// Per 16x16 tile: whether at least half of it lies in `regions`.
    func hintedTiles(_ regions: [Rect]) -> [Bool] {
        let tx = tilesX, ty = tilesY
        var covered = [Int](repeating: 0, count: tx * ty)
        let screen = Rect(0, 0, width, height)
        for region in regions {
            let r = region.intersection(screen)
            guard !r.isEmpty else { continue }
            for y in (r.y / 16)...((r.maxY - 1) / 16) {
                for x in (r.x / 16)...((r.maxX - 1) / 16) {
                    let tile = Rect(x * 16, y * 16, 16, 16).intersection(r)
                    covered[y * tx + x] += tile.w * tile.h
                }
            }
        }
        return (0..<(tx * ty)).map { t in
            let x = t % tx, y = t / tx
            let area = (min(width, x * 16 + 16) - x * 16) * (min(height, y * 16 + 16) - y * 16)
            return covered[t] * 2 >= area && covered[t] > 0
        }
    }

    /// Keeps only tiles in 4-connected areas of at least `minTiles`.
    static func bigAreas(_ tiles: [Bool], tx: Int, ty: Int, minTiles: Int) -> [Bool] {
        var out = [Bool](repeating: false, count: tiles.count)
        var visited = [Bool](repeating: false, count: tiles.count)
        for start in tiles.indices where tiles[start] && !visited[start] {
            var stack = [start], area: [Int] = []
            visited[start] = true
            while let t = stack.popLast() {
                area.append(t)
                let x = t % tx, y = t / tx
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < tx && ny < ty {
                    let n = ny * tx + nx
                    if tiles[n] && !visited[n] { visited[n] = true; stack.append(n) }
                }
            }
            if area.count >= minTiles { for t in area { out[t] = true } }
        }
        return out
    }

    // MARK: - JPEG bands

    /// Bytes of the lossless form of `rect` (band data, without framing).
    func losslessSize(_ rect: Rect, frame: [UInt16]) -> Int {
        var total = 0
        for y in rect.y..<rect.maxY {
            let start = y * width + rect.x
            let rle = allowRLE ? Pixels.rleSize(frame[start..<start + rect.w]) : rect.w * 2
            total += min(rle, rect.w * 2)
        }
        return total + (total / (maxPayload - Wire.drawHeader) + 1) * 30
    }

    /// `rect` as JPEG DRAWs: one transform, then cut at MCU rows (and, if a
    /// single row is too big, at MCU columns) into pieces that each fit one
    /// packet and the board's buffer and decode on their own.
    func jpegCommands(_ rect: Rect, frame: [UInt16], source: [UInt32]?, quality: Int) -> (commands: [DrawCommand], bytes: Int)? {
        let mode = lossy.mode
        let pixels: [UInt32]
        let stride: Int
        let origin: Rect
        if let source {
            pixels = source
            stride = width
            origin = rect
        } else {
            // Expand RGB565 to 8 bits for just this rectangle.
            var px = [UInt32](repeating: 0, count: rect.w * rect.h)
            for y in 0..<rect.h {
                for x in 0..<rect.w {
                    let v = frame[(rect.y + y) * width + rect.x + x]
                    let r = UInt32(v >> 11), g = UInt32((v >> 5) & 0x3F), b = UInt32(v & 0x1F)
                    px[y * rect.w + x] = (r << 3 | r >> 2) << 24 | (g << 2 | g >> 4) << 16 | (b << 3 | b >> 2) << 8 | 0xFF
                }
            }
            pixels = px
            stride = rect.w
            origin = Rect(0, 0, rect.w, rect.h)
        }
        let c = JPEGEncoder.transform(pixels: pixels, stride: stride, rect: origin, mode: mode, lumaQuality: quality, chromaQuality: quality)
        let limit = maxPayload - Wire.drawHeader - JPEG.wireHeader
        let mcu = mode.mcu
        var out: [DrawCommand] = []
        var bytes = 0

        func emit(_ writer: JPEGEncoder.ScanWriter, rows: Range<Int>, cols: Range<Int>) {
            let x = rect.x + cols.lowerBound * mcu, y = rect.y + rows.lowerBound * mcu
            let w = min(rect.maxX, rect.x + cols.upperBound * mcu) - x
            let h = min(rect.maxY, rect.y + rows.upperBound * mcu) - y
            let data = JPEG.wire(mode: mode, lumaQuality: quality, chromaQuality: quality, scan: writer.finished())
            out.append(DrawCommand(x: x, y: y, w: w, h: h, encoding: .jpeg, data: data))
            bytes += data.count + Wire.drawHeader + 8
        }

        func cut(rows: Range<Int>, cols: Range<Int>) -> Bool {
            var r = rows.lowerBound
            while r < rows.upperBound {
                var writer = JPEGEncoder.ScanWriter(c, columns: cols)
                writer.addRow(r)
                if writer.size > limit {
                    // One MCU row is too big: halve it across.
                    guard cols.count > 1 else { return false }
                    let mid = cols.lowerBound + cols.count / 2
                    guard cut(rows: r..<r + 1, cols: cols.lowerBound..<mid), cut(rows: r..<r + 1, cols: mid..<cols.upperBound) else { return false }
                    r += 1
                    continue
                }
                var end = r + 1
                let w = min(rect.maxX, rect.x + cols.upperBound * mcu) - (rect.x + cols.lowerBound * mcu)
                while end < rows.upperBound {
                    let h = min(rect.maxY, rect.y + (end + 1) * mcu) - (rect.y + r * mcu)
                    if w * h > JPEG.maxWirePixels { break }
                    let mark = writer.mark
                    writer.addRow(end)
                    if writer.size > limit {
                        writer.reset(to: mark)
                        break
                    }
                    end += 1
                }
                emit(writer, rows: r..<end, cols: cols)
                r = end
            }
            return true
        }

        // Columns narrow enough that one MCU row fits the board's buffer.
        let maxCols = max(1, JPEG.maxWirePixels / (mcu * mcu))
        var col = 0
        while col < c.columns {
            let next = min(c.columns, col + maxCols)
            guard cut(rows: 0..<c.rows, cols: col..<next) else { return nil }
            col = next
        }
        return (out, bytes)
    }

    // MARK: - Dirty rectangles

    /// Rectangles covering every pixel that differs between `old` and `new`
    /// (the whole screen if `old` is nil). They never overlap.
    public static func dirtyRects(old: [UInt16]?, new: [UInt16], width: Int, height: Int) -> [Rect] {
        guard old != nil else { return [Rect(0, 0, width, height)] }
        let mask = dirtyTiles(old: old, new: new, width: width, height: height)
        return rects(mask: mask, whole: nil, old: old, new: new, width: width, height: height)
    }

    /// Per 16x8 tile, row by row: whether any pixel differs.
    static func dirtyTiles(old: [UInt16]?, new: [UInt16], width: Int, height: Int) -> [Bool] {
        let tilesX = (width + tileW - 1) / tileW, tilesY = (height + tileH - 1) / tileH
        guard let old else { return [Bool](repeating: true, count: tilesX * tilesY) }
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
        return dirty
    }

    /// Runs of set tiles per tile row; identical runs on consecutive rows
    /// merge into one rectangle (in tile units).
    static func mergeRuns(_ mask: [Bool], tx tilesX: Int, ty tilesY: Int) -> [Rect] {
        var open: [Int: (tx0: Int, ty0: Int)] = [:] // keyed by tx1
        var tileRects: [Rect] = []
        for ty in 0..<tilesY {
            var runs: [(Int, Int)] = []
            var tx = 0
            while tx < tilesX {
                guard mask[ty * tilesX + tx] else { tx += 1; continue }
                let start = tx
                while tx < tilesX, mask[ty * tilesX + tx] { tx += 1 }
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
            for (tx1, o) in open { tileRects.append(Rect(o.tx0, o.ty0, tx1 - o.tx0, ty - o.ty0)) }
            open = next
        }
        for (tx1, o) in open { tileRects.append(Rect(o.tx0, o.ty0, tx1 - o.tx0, tilesY - o.ty0)) }
        return tileRects.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    /// Rectangles for a mask of 16x8 tiles, each trimmed to the bounding box
    /// of pixels that differ between `old` and `new` (and of every tile
    /// marked in `whole`, which is sent entire).
    static func rects(mask: [Bool], whole: [Bool]?, old: [UInt16]?, new: [UInt16], width: Int, height: Int) -> [Rect] {
        let tilesX = (width + tileW - 1) / tileW, tilesY = (height + tileH - 1) / tileH
        var rects: [Rect] = []
        for t in mergeRuns(mask, tx: tilesX, ty: tilesY) {
            let x0 = t.x * tileW, x1 = min(width, t.maxX * tileW)
            let y0 = t.y * tileH, y1 = min(height, t.maxY * tileH)
            guard let old else {
                rects.append(Rect(x0, y0, x1 - x0, y1 - y0))
                continue
            }
            var minX = x1, maxX = x0 - 1, minY = y1, maxY = y0 - 1
            if let whole {
                for ty in t.y..<t.maxY {
                    for tx in t.x..<t.maxX where whole[ty * tilesX + tx] {
                        minX = min(minX, tx * tileW); maxX = max(maxX, min(width, (tx + 1) * tileW) - 1)
                        minY = min(minY, ty * tileH); maxY = max(maxY, min(height, (ty + 1) * tileH) - 1)
                    }
                }
            }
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
    /// rows that fit one packet each, every band in the smallest exact
    /// encoding the board takes.
    public func commands(for rect: Rect, in frame: [UInt16]) -> [DrawCommand] {
        let runLength = runLengthCommands(for: rect, in: frame)
        let runLengthBytes = runLength.reduce(0) { $0 + $1.data.count }
        // Nothing to gain on a few bytes: the shortest DEFLATE stream for
        // one pixel is four.
        guard allowDeflate, runLengthBytes > 6 else { return runLength }
        let maxData = maxPayload - Wire.drawHeader
        let rowBytes = rect.w * 2
        var bytes = [UInt8](repeating: 0, count: rowBytes * rect.h)
        for row in 0..<rect.h {
            let start = (rect.y + row) * width + rect.x
            for x in 0..<rect.w {
                let v = frame[start + x]
                bytes[row * rowBytes + 2 * x] = UInt8(v >> 8)
                bytes[row * rowBytes + 2 * x + 1] = UInt8(v & 0xFF)
            }
        }
        func cost(_ commands: [DrawCommand]) -> Int {
            commands.reduce(0) { $0 + Wire.framedSize(payload: Wire.drawHeader + $1.data.count) }
        }
        // DEFLATE565 wins only by more than the board spends inflating it.
        let handicap = deflateHandicap
        func deflateWins(_ draw: DrawCommand, over exact: [DrawCommand]) -> Bool {
            Double(cost([draw])) + handicap.fixed + handicap.perPixel * Double(draw.w * draw.h) < Double(cost(exact))
        }
        return bytes.withUnsafeBytes { all -> [DrawCommand] in
            // Compressed bytes a row takes, to guess how many rows a
            // packet holds. A rectangle that may fit one packet is tried
            // whole; for a bigger one DEFLATE is taken to be a third of
            // the run-length size, and the first band corrects that.
            var bytesPerRow = Double(runLengthBytes) / 3 / Double(rect.h)
            if runLengthBytes <= 4 * maxData {
                let whole = deflater.deflate(all)
                if whole.count <= maxData {
                    let draw = DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: whole)
                    return deflateWins(draw, over: runLength) ? [draw] : runLength
                }
                bytesPerRow = Double(whole.count) / Double(rect.h)
            }
            var out: [DrawCommand] = []
            var row = 0
            while row < rect.h {
                let band = deflateBand(all, rowBytes: rowBytes, from: row, of: rect.h, maxData: maxData, bytesPerRow: bytesPerRow)
                let rows = band?.rows ?? 1
                let exact = runLengthCommands(for: Rect(rect.x, rect.y + row, rect.w, rows), in: frame)
                if let band {
                    bytesPerRow = Double(band.data.count) / Double(rows)
                    let draw = DrawCommand(x: rect.x, y: rect.y + row, w: rect.w, h: rows, encoding: .deflate565, data: band.data)
                    if deflateWins(draw, over: exact) { out.append(draw) } else { out += exact }
                } else {
                    out += exact
                }
                row += rows
            }
            return out
        }
    }

    /// As many rows from `row` on as make a DEFLATE stream that fits
    /// `maxData` bytes, with that stream; nil when not even one row does.
    /// Every band is a stream of its own, so its size is only known by
    /// compressing it: this tries a row count (from `bytesPerRow`), then
    /// closes in on the limit from how full the packet came out. It stops
    /// at a band that is at least 93 % full or one row short of too many,
    /// usually after one or two tries, and after five tries takes the
    /// fullest band found: a slightly emptier packet is cheaper than more
    /// passes of zlib. Sizes do not grow evenly with rows (a dense strip
    /// between flat ones is a step), so once a count that fits and one that
    /// does not are known, every try narrows the gap by at least a quarter.
    private func deflateBand(_ all: UnsafeRawBufferPointer, rowBytes: Int, from row: Int, of total: Int, maxData: Int,
                             bytesPerRow: Double) -> (rows: Int, data: [UInt8])? {
        let remaining = total - row
        var fits = 0, fitsSize = 0
        var tooMany = remaining + 1, tooManySize = 0
        var best: [UInt8]?
        var guess = min(remaining, max(1, Int(Double(maxData) / max(1, bytesPerRow) * 0.97)))
        var tries = 0
        while true {
            let data = deflater.deflate(UnsafeRawBufferPointer(rebasing: all[(row * rowBytes)..<((row + guess) * rowBytes)]))
            tries += 1
            if data.count <= maxData {
                fits = guess
                fitsSize = data.count
                best = data
                if data.count * 100 >= maxData * 93 { break }
            } else {
                tooMany = guess
                tooManySize = data.count
            }
            if tooMany - fits <= 1 || (fits > 0 && tries >= 5) { break }
            var next: Int
            if fits > 0, tooMany <= remaining {
                // Both ends known: aim between them by their sizes.
                let span = tooMany - fits
                let share = Double(maxData - fitsSize) / Double(max(1, tooManySize - fitsSize))
                let margin = max(1, span / 4)
                next = min(tooMany - margin, max(fits + margin, fits + Int(Double(span) * share * 0.97)))
            } else {
                next = Int(Double(guess) * Double(maxData) / Double(max(1, data.count)) * 0.97)
                if fits == 0 { next = min(next, guess * 3 / 4) }
            }
            guess = min(tooMany - 1, max(fits + 1, next))
        }
        return best.map { (fits, $0) }
    }

    /// `commands(for:in:)` with RAW565 and RLE565 only.
    func runLengthCommands(for rect: Rect, in frame: [UInt16]) -> [DrawCommand] {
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

/// What a DEFLATE565 DRAW costs a board beyond its bytes, measured on a real
/// one (ESP32 at 240 MHz, ST7789, 767 samples of 100 DRAWs each, least
/// squares over pixels): firmware 0.4 checks every stream and then inflates
/// it, 0.75 ms a DRAW and 0.284 us a pixel; firmware 0.5 inflates once and
/// keeps the tables of the fixed code, an estimated 0.06 ms a DRAW and
/// 0.175 us a pixel. RLE565 and RAW565 cost next to nothing to decode. The
/// panel's share is the same for every encoding and not counted here.
public struct DeflateCost: Sendable, Equatable {
    /// Seconds per DRAW, whatever its size.
    public var fixed: Double
    /// Seconds per pixel.
    public var perPixel: Double

    public init(fixed: Double, perPixel: Double) {
        self.fixed = fixed
        self.perPixel = perPixel
    }

    /// Firmware before 0.5: `gz_check`, then `gz_inflate`.
    public static let twoPass = DeflateCost(fixed: 0.000_749, perPixel: 0.284e-6)
    /// Firmware 0.5 and later: one pass, fixed tables kept. The fixed part
    /// is an estimate until a board has logged it.
    public static let onePass = DeflateCost(fixed: 0.000_06, perPixel: 0.175e-6)

    public static func of(firmware: (UInt8, UInt8, UInt8)) -> DeflateCost {
        firmware.0 > 0 || firmware.1 >= 5 ? .onePass : .twoPass
    }

    /// The cost as bytes of line time at `bytesPerSecond`, for
    /// `FrameEncoder.deflateHandicap`.
    public func handicap(bytesPerSecond: Double) -> (fixed: Double, perPixel: Double) {
        (fixed * bytesPerSecond, perPixel * bytesPerSecond)
    }
}
