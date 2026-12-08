import Foundation
import GlanceCore
import GlanceProtocol

// Conformance streams for SCROLL (docs/protocol.md 5.1) and for DEFLATE565
// drawn in one pass: what a real session writes during a page slide, and
// hand-fed packets for the rules around it.

/// Keeps every byte a session writes to a virtual board.
private final class RecordingTransport: ByteTransport {
    var onReceive: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    let inner: VirtualBoardTransport
    var written: [UInt8] = []

    init(_ inner: VirtualBoardTransport) {
        self.inner = inner
        inner.onReceive = { [weak self] in self?.onReceive?($0) }
    }

    func write(_ data: Data) {
        written += data
        inner.write(data)
    }

    func close() { inner.close() }
}

extension Conformance {
    /// The bytes of a session that shows `from`, slides to `to` and, with
    /// `then`, starts a second slide that many steps into the first.
    static func slideStream(from: Bitmap, to: Bitmap, direction: Direction,
                            then: (page: Bitmap, direction: Direction, afterSteps: Int)? = nil) -> [UInt8] {
        var now = 100.0
        let board = VirtualBoard(uid: [0, 0, 0, 0, 0, 0], clock: { now })
        let link = board.makeTransport()
        let recorder = RecordingTransport(link)
        let session = BoardSession(transport: recorder, clock: { now })
        session.fasterRates = []
        session.wallClock = { (1_796_646_480, 60) }
        var pending: Bitmap? = from
        session.nextFrame = { _ in
            defer { pending = nil }
            return pending
        }
        func run(_ seconds: Double, until done: () -> Bool = { false }) {
            let end = now + seconds
            while now < end, !done() {
                link.pump(maxRounds: 1)
                session.tick()
                board.tick()
                now += 0.002
            }
        }
        session.start()
        run(0.3)
        precondition(session.slide(to: to, direction: direction), "the virtual board scrolls")
        if let then {
            var steps = 0
            session.onSlideFrame = { _ in steps += 1 }
            run(1) { steps >= then.afterSteps }
            precondition(session.slide(to: then.page, direction: then.direction))
        }
        run(1) { !session.isSliding }
        run(0.02)
        precondition(session.stats.slides == (then == nil ? 1 : 2) && board.scrollOffset == 0)
        return recorder.written
    }

    /// `stream` up to and including its `count`-th frame with a SCROLL in it.
    static func cut(_ stream: [UInt8], afterSlideSteps count: Int) -> [UInt8] {
        var framer = PacketFramer()
        var steps = 0, inStep = false
        for (i, byte) in stream.enumerated() {
            for case .packet(let p) in framer.push([byte]) {
                if case .scroll = p { inStep = true }
                if case .frameEnd = p, inStep {
                    inStep = false
                    steps += 1
                    if steps == count { return Array(stream[...i]) }
                }
            }
        }
        return stream
    }

    static func scrollCases(seq: inout UInt16) -> [Case] {
        var cases: [Case] = []
        let hello = Packet.hello(version: 1).encoded()
        let a = render(Gallery.all[1], frames: 1, fps: 1)[0]
        let b = render(Gallery.all[6], frames: 1, fps: 1)[0]
        let c = render(Gallery.all[3], frames: 1, fps: 1)[0]

        // Whole slides: frame memory ends as the new page, the offset at 0.
        let left = slideStream(from: a, to: b, direction: .left)
        cases.append(Case(name: "scroll-left", stream: left, expected: b))
        cases.append(Case(name: "scroll-right", stream: slideStream(from: b, to: a, direction: .right), expected: a))
        // A second swipe during a slide.
        cases.append(Case(name: "scroll-twice", stream: slideStream(from: a, to: b, direction: .left, then: (c, .right, 4)), expected: c))
        // A slide that stops half way (the host went away): memory is part
        // old page, part new, and the offset is where the last step put it.
        cases.append(Case(name: "scroll-midway", stream: cut(left, afterSlideSteps: 5), expected: nil))
        // The host comes back: HELLO puts the offset at 0, the repaint follows.
        var back = cut(left, afterSlideSteps: 5) + hello
        seq &+= 1
        back += FrameEncoder().encodeFrame(c, seq: seq)!.bytes
        cases.append(Case(name: "scroll-resumed", stream: back, expected: c))

        // The rules, packet by packet.
        var rules = hello
        rules += Packet.scroll(offset: 100).encoded()                     // idle: ignored
        seq &+= 1
        rules += FrameEncoder().encodeFrame(a, seq: seq)!.bytes
        rules += Packet.scroll(offset: 100).encoded()
        rules += Packet.scroll(offset: 320).encoded()                     // out of range: an error
        rules += Packet.scroll(offset: 0xFFFF).encoded()                  // the same
        rules += Packet.unknown(type: MessageType.scroll, payload: [5]).encoded()   // short: an error
        rules += Packet.unknown(type: MessageType.scroll, payload: [7, 0, 9]).encoded() // longer: the first two bytes count
        // DRAW addresses frame memory whatever the offset.
        let picture = a.copy()
        for x in 0..<4 { picture[x, 0] = Color(0xFF0000) }
        rules += Packet.draw(DrawCommand(x: 0, y: 0, w: 4, h: 1, encoding: .rle565, data: [0x82, 0xF8, 0x00])).encoded()
        seq &+= 1
        rules += Packet.frameEnd(seq: seq).encoded()
        rules += Packet.scroll(offset: 319).encoded()
        cases.append(Case(name: "scroll-rules", stream: rules, expected: picture))
        // BYE brings the board's own idle screen, unscrolled. (What that
        // screen looks like is the board's business, so a frame follows.)
        seq &+= 1
        cases.append(Case(name: "scroll-bye", stream: rules + Packet.bye.encoded() + FrameEncoder().encodeFrame(a, seq: seq)!.bytes, expected: a))

        // DEFLATE565 in one pass: a stream cut short is drawn up to its
        // last full window and counted as bad; so is one whose rectangle is
        // a row too tall. The repaint after it puts the picture right.
        var damaged = hello
        seq &+= 1
        damaged += FrameEncoder().encodeFrame(a, seq: seq)!.bytes
        let source = Pixels.rgb565(b)
        func stream(_ rect: Rect) -> [UInt8] {
            var pixels = [UInt8]()
            for y in rect.y..<rect.maxY {
                for x in rect.x..<rect.maxX {
                    let p = source[y * 320 + x]
                    pixels += [UInt8(p >> 8), UInt8(p & 0xFF)]
                }
            }
            return Deflater().deflate(pixels)
        }
        // The tallest band from row 40 whose stream fits one packet: at
        // least three windows of pixels.
        var rect = Rect(0, 40, 320, 96)
        while stream(rect).count > Wire.maxPayload - Wire.drawHeader { rect = Rect(0, 40, 320, rect.h - 4) }
        let good = stream(rect)
        precondition(rect.w * rect.h * 2 >= 3 * Inflate.window && good.count > 64, "a band of several windows is needed")
        damaged += Packet.draw(DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: Array(good.dropLast(12)))).encoded()
        damaged += Packet.draw(DrawCommand(x: rect.x, y: rect.maxY + 2, w: rect.w, h: rect.h + 1, encoding: .deflate565, data: good)).encoded()
        seq &+= 1
        damaged += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "deflate-partial", stream: damaged, expected: nil))
        seq &+= 1
        let repair = FrameEncoder()
        repair.allowDeflate = true
        cases.append(Case(name: "deflate-partial-repaired", stream: damaged + repair.encodeFrame(b, seq: seq)!.bytes, expected: b))
        return cases
    }
}
