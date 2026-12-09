#if canImport(CZlib)
import CZlib
#endif
import XCTest
import GlanceCore
@testable import GlanceProtocol

/// The DEFLATE565 encoding (docs/protocol.md, section 4.2): the zlib
/// encoder, the Swift twin of the firmware's inflater, how the frame encoder
/// chooses and splits, and what an older board gets.
final class Deflate565Tests: XCTestCase {
    /// Whether zlib is here for a second opinion (Windows has no system zlib).
    #if canImport(CZlib)
    static let haveZlib = true
    #else
    static let haveZlib = false

    private func zlibInflate(_ data: [UInt8], count: Int) -> [UInt8]? { nil }
    #endif

    #if canImport(CZlib)
    /// zlib's own inflate, as a second opinion: the bytes of a raw stream of
    /// exactly `count` bytes, or nil.
    private func zlibInflate(_ data: [UInt8], count: Int) -> [UInt8]? {
        var stream = z_stream()
        guard glance_inflate_init(&stream, 15) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var out = [UInt8](repeating: 0, count: max(1, count))
        var input = data.isEmpty ? [0] : data
        let status: Int32 = input.withUnsafeMutableBufferPointer { i in
            out.withUnsafeMutableBufferPointer { o in
                stream.next_in = i.baseAddress
                stream.avail_in = UInt32(data.count)
                stream.next_out = o.baseAddress
                stream.avail_out = UInt32(count)
                return CZlib.inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.avail_in == 0, Int(stream.total_out) == count else { return nil }
        return Array(out[0..<count])
    }
    #endif

    private func bytes(_ frame: [UInt16], _ rect: Rect, width: Int = Wire.width) -> [UInt8] {
        var out: [UInt8] = []
        for y in rect.y..<rect.maxY {
            for x in rect.x..<rect.maxX { out.append(UInt8(frame[y * width + x] >> 8)); out.append(UInt8(frame[y * width + x] & 0xFF)) }
        }
        return out
    }

    private func deflateEncoder(maxPayload: Int = Wire.maxPayload) -> FrameEncoder {
        let e = FrameEncoder(maxPayload: maxPayload)
        e.allowDeflate = true
        return e
    }

    /// Data of every flavour through zlib at the host's settings and
    /// others (stored blocks at level 0), back through the Swift inflater
    /// and through zlib's.
    func testInflateReadsWhatZlibWrites() {
        var rng = SystemRandomNumberGenerator()
        var samples: [[UInt8]] = [[7], [1, 2], [UInt8](repeating: 0x42, count: 9000)]
        samples.append((0..<5000).map { _ in UInt8.random(in: 0...255, using: &rng) })
        samples.append((0..<20000).map { UInt8(truncatingIfNeeded: ($0 / 640) &* 31 &+ ($0 % 7)) })
        samples.append((0..<9000).map { $0 % 640 < 600 ? UInt8($0 % 640 / 40) : UInt8.random(in: 0...3, using: &rng) })
        for entry in Gallery.all.prefix(3) {
            samples.append(bytes(Pixels.rgb565(Screens.frames(entry, count: 1)[0]), Rect(0, 0, 320, 240)))
        }
        var blockTypes = Set<UInt8>()
        for sample in samples {
            for level in [0, 1, 9] as [Int32] {
                let stream = Deflater(level: level).deflate(sample)
                blockTypes.insert((stream[0] >> 1) & 3)
                XCTAssertEqual(Inflate.inflate(stream, count: sample.count), sample, "\(sample.count) bytes at level \(level)")
                if Self.haveZlib { XCTAssertEqual(zlibInflate(stream, count: sample.count), sample) }
                // Never another size, never a byte less or more.
                XCTAssertNil(Inflate.inflate(stream, count: sample.count + 1))
                XCTAssertNil(Inflate.inflate(stream, count: sample.count - 1))
                XCTAssertNil(Inflate.inflate(Array(stream.dropLast()), count: sample.count))
                XCTAssertNil(Inflate.inflate(stream + [0], count: sample.count))
            }
        }
        XCTAssertEqual(blockTypes, [0, 1, 2], "stored, fixed and dynamic blocks were all seen")
        XCTAssertNil(Inflate.inflate([], count: 2))
        XCTAssertNil(Inflate.inflate([0x07], count: 2), "block type 3")
    }

    /// A reusable `Deflater` gives the same stream every time, whatever it
    /// compressed before.
    func testDeflaterIsReusable() {
        let d = Deflater()
        let a = [UInt8](repeating: 3, count: 4000), b = (0..<3000).map { UInt8(truncatingIfNeeded: $0 * 13) }
        let first = d.deflate(a)
        _ = d.deflate(b)
        XCTAssertEqual(d.deflate(a), first)
        XCTAssertEqual(Deflater().deflate(a), first)
        XCTAssertEqual(d.deflate([UInt8]()).count, 2, "an empty stream is one empty fixed block")
    }

    /// The board keeps 4 KB of history: a stream whose matches reach
    /// further back is refused, though zlib itself reads it.
    func testMatchesBeyondTheWindowAreRefused() {
        var data: [UInt8] = []
        var state: UInt64 = 5
        for i in 0..<12000 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            data.append(i < 5000 ? UInt8(truncatingIfNeeded: state >> 33) : data[i - 5000])
        }
        let far = Deflater(windowBits: 15).deflate(data)
        XCTAssertLessThan(far.count, 6000, "the repeats were found")
        if Self.haveZlib { XCTAssertEqual(zlibInflate(far, count: data.count), data) }
        XCTAssertNil(Inflate.inflate(far, count: data.count))
        // The host's own window never does that.
        XCTAssertEqual(Inflate.inflate(Deflater().deflate(data), count: data.count), data)
    }

    /// Damaged streams: whatever the Swift inflater still takes, zlib takes
    /// too, with the same bytes (the firmware's C decoder is held to the
    /// same in scripts/test-protocol.sh).
    func testDamagedStreamsAgreeWithZlib() throws {
        try XCTSkipUnless(Self.haveZlib, "needs the system zlib as the second opinion; Windows has none")
        let frame = Pixels.rgb565(Screens.frames(Gallery.all[0], count: 1)[0])
        let rect = Rect(0, 0, 320, 24)
        let plain = bytes(frame, rect)
        let good = Deflater().deflate(plain)
        var state: UInt64 = 99
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 33)
        }
        var accepted = 0
        for i in 0..<1500 {
            var d = good
            for _ in 0...(next() % 3) {
                let at = next() % (i % 2 == 0 ? min(d.count, 60) : d.count)
                if i % 3 == 0 { d[at] ^= UInt8(1 << (next() % 8)) } else { d[at] = UInt8(next() & 0xFF) }
            }
            if let mine = Inflate.inflate(d, count: plain.count) {
                accepted += 1
                XCTAssertEqual(zlibInflate(d, count: plain.count), mine, "damage \(i)")
            }
        }
        XCTAssertGreaterThan(accepted, 0, "some damage only changes pixels")
        XCTAssertLessThan(accepted, 1500)
    }

    /// Every gallery screen, full and animated, through the encoder with
    /// DEFLATE565 into a virtual board: the picture arrives exactly, every
    /// DRAW fits a packet, and a full frame is well under its RLE565 size.
    func testGalleryScreensRoundTrip() {
        for entry in Gallery.all {
            let frames = Screens.frames(entry, count: 6, fps: Double(max(1, entry.make().framesPerSecond)))
            let encoder = deflateEncoder()
            let board = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
            for (i, frame) in frames.enumerated() {
                guard let encoded = encoder.encodeFrame(frame, seq: UInt16(i)) else { continue }
                for c in encoded.commands {
                    XCTAssertLessThanOrEqual(Wire.drawHeader + c.data.count, Wire.maxPayload, entry.id)
                }
                board.receive(encoded.bytes)
                XCTAssertTrue(board.framebuffer == Pixels.rgb565(frame), "\(entry.id) frame \(i)")
                if i == 0 {
                    let plain = FrameEncoder.encodedSize(of: frame)
                    XCTAssertLessThan(Double(encoded.bytes.count), Double(plain) / 1.8, "\(entry.id): \(encoded.bytes.count) against \(plain) as RLE565")
                    XCTAssertEqual(encoded.bytes.count, FrameEncoder.encodedSize(of: frame, deflate: true))
                    XCTAssertTrue(encoded.commands.contains { $0.encoding == .deflate565 })
                }
            }
            XCTAssertEqual(board.stats.badDraws, 0, entry.id)
            XCTAssertEqual(board.stats.errors, 0, entry.id)
            XCTAssertGreaterThan(encoder.stats.deflateDraws, 0)
            XCTAssertLessThanOrEqual(encoder.stats.deflateBytes, encoder.stats.losslessBytes)
        }
    }

    /// Each rectangle goes in the smallest form: a changed pixel or two
    /// stay RLE565, noise stays RAW565, and nothing is ever bigger than it
    /// was without DEFLATE565.
    func testSmallestEncodingWins() {
        let base = Screens.frames(Gallery.all[0], count: 1)[0]
        let encoder = deflateEncoder(), plain = FrameEncoder()
        _ = encoder.encodeFrame(base, seq: 0)
        _ = plain.encodeFrame(base, seq: 0)
        let dot = base.copy()
        dot[100, 100] = Color(0xFF00FF)
        dot[101, 100] = Color(0xFF00FF)
        let small = encoder.encodeFrame(dot, seq: 1)
        XCTAssertEqual(small?.commands.map(\.encoding), [.rle565])
        XCTAssertEqual(small?.bytes, plain.encodeFrame(dot, seq: 1)?.bytes)

        let noise = deflateEncoder().encodeFrame(Screens.noise(seed: 3), seq: 0)
        XCTAssertEqual(Set(noise?.commands.map(\.encoding) ?? []), [.raw565])
        XCTAssertEqual(noise?.bytes.count, FrameEncoder.encodedSize(of: Screens.noise(seed: 3)))

        // Animated diffs of every screen: never more bytes than before.
        for entry in Gallery.all {
            let frames = Screens.frames(entry, count: 8, fps: Double(max(1, entry.make().framesPerSecond)))
            let a = deflateEncoder(), b = FrameEncoder()
            for (i, frame) in frames.enumerated() {
                let with = a.encodeFrame(frame, seq: UInt16(i))?.bytes.count ?? 0
                let without = b.encodeFrame(frame, seq: UInt16(i))?.bytes.count ?? 0
                // COBS adds a byte per zero-free stretch of 254, which the
                // encoder's estimate rounds: allow that much.
                XCTAssertLessThanOrEqual(with, without + 2 + without / 250, "\(entry.id) frame \(i)")
            }
        }
    }

    /// A rectangle whose stream does not fit one packet is cut into bands
    /// of whole rows, each a stream of its own that fits; the bands tile
    /// the rectangle from the top and decode alone.
    func testBandsAtTheSizeLimit() {
        let frame = Pixels.rgb565(Screens.frames(Gallery.all[0], count: 1)[0])
        for (maxPayload, rect) in [(Wire.maxPayload, Rect(0, 0, 320, 240)), (Wire.maxPayload, Rect(7, 3, 301, 229)),
                                   (1024, Rect(0, 0, 320, 240)), (700, Rect(40, 60, 200, 100))] {
            let encoder = deflateEncoder(maxPayload: maxPayload)
            let commands = encoder.commands(for: rect, in: frame)
            XCTAssertGreaterThan(commands.count, 1, "\(rect) at \(maxPayload) needs more than one packet")
            var y = rect.y
            var fb = [UInt16](repeating: 0xFFFF, count: 320 * 240)
            var fullest = 0
            for c in commands {
                XCTAssertEqual(c.x, rect.x)
                XCTAssertEqual(c.w, rect.w)
                XCTAssertEqual(c.y, y, "bands follow each other")
                XCTAssertLessThanOrEqual(Wire.drawHeader + c.data.count, maxPayload)
                XCTAssertNotNil(Pixels.decode(c), "a band decodes on its own")
                Pixels.apply(c, to: &fb)
                if c.encoding == .deflate565 { fullest = max(fullest, Wire.drawHeader + c.data.count) }
                y += c.h
            }
            XCTAssertEqual(y, rect.maxY, "the bands cover the rectangle")
            XCTAssertEqual(bytes(fb, rect), bytes(frame, rect))
            XCTAssertGreaterThan(fullest * 100, maxPayload * 90, "bands are filled: fullest \(fullest) of \(maxPayload)")
            // One row more in the fullest band would not have fit: no band
            // could simply have been merged with the next.
            for (a, b) in zip(commands, commands.dropFirst()) where a.encoding == .deflate565 && b.encoding == .deflate565 {
                let merged = Deflater().deflate(bytes(frame, Rect(rect.x, a.y, rect.w, a.h + b.h)))
                XCTAssertGreaterThan(Wire.drawHeader + merged.count, maxPayload)
            }
        }
    }

    /// Rows of noise next to rows that compress: the encoder goes on in
    /// RAW565 where one row's stream would not fit a small packet, and back
    /// to DEFLATE565 after it.
    func testARowThatDoesNotCompressFallsBack() {
        var frame = [UInt16](repeating: 0x1234, count: 320 * 240)
        var state: UInt64 = 1
        for i in (100 * 320)..<(110 * 320) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            frame[i] = UInt16(truncatingIfNeeded: state >> 40)
        }
        for i in (110 * 320)..<frame.count { frame[i] = UInt16(i % 320 / 16 * 0x0841) }
        let encoder = deflateEncoder(maxPayload: 650) // exactly one RAW565 row
        let commands = encoder.commands(for: Rect(0, 0, 320, 240), in: frame)
        var fb = [UInt16](repeating: 0, count: 320 * 240)
        for c in commands {
            XCTAssertLessThanOrEqual(Wire.drawHeader + c.data.count, 650)
            XCTAssertNotNil(Pixels.decode(c))
            Pixels.apply(c, to: &fb)
        }
        XCTAssertTrue(fb == frame)
        XCTAssertEqual(commands.filter { $0.y >= 100 && $0.y < 110 }.map(\.encoding), [PixelEncoding](repeating: .raw565, count: 10))
        XCTAssertEqual(commands.first?.encoding, .deflate565)
        XCTAssertEqual(commands.last?.encoding, .deflate565)
    }

    /// DEFLATE565 DRAWs a board counts as bad, and the next ACK reports.
    /// Firmware 0.5 draws while it inflates: a stream that goes wrong after
    /// a full 4096-byte window has that window on the panel, and nothing
    /// else of a bad stream ever is.
    func testBoardCountsBadStreams() {
        let board = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
        let base = Screens.frames(Gallery.all[1], count: 1)[0]
        let frame = Pixels.rgb565(base)
        board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
        board.receive(FrameEncoder().encodeFrame(base, seq: 1)!.bytes)
        XCTAssertTrue(board.framebuffer == frame)
        var acks: [Packet] = []
        var framer = PacketFramer()
        board.onSend = { data in
            for case .packet(let p) in framer.push(data) { if case .ack = p { acks.append(p) } }
        }
        let rect = Rect(10, 20, 64, 32)
        let white = [UInt8](repeating: 0xFF, count: rect.w * rect.h * 2)
        let good = Deflater().deflate(white)
        var type3 = good
        type3[0] |= 0x06
        let bad: [DrawCommand] = [
            DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: Array(good.dropLast())),
            DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: good + [0]),
            DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h - 1, encoding: .deflate565, data: good),
            DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h + 1, encoding: .deflate565, data: good),
            DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: type3),
            DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: []),
            DrawCommand(x: 300, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: good),
        ]
        // The rectangle is exactly one window. Two of the streams fill one
        // before their fault shows: the one with a byte after its end, and
        // the one too short for a rectangle a row taller. Both leave 64 x 32
        // white pixels on the panel.
        let partial: Set<Int> = [1, 3]
        var expected = frame
        for (i, d) in bad.enumerated() {
            XCTAssertNil(Pixels.decode(d))
            XCTAssertFalse(Pixels.validate(d))
            let drawn = Pixels.drawn(d)
            if partial.contains(i) {
                XCTAssertEqual(drawn?.complete, false)
                XCTAssertEqual(drawn?.pixels, [UInt16](repeating: 0xFFFF, count: rect.w * rect.h))
                for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX { expected[y * 320 + x] = 0xFFFF } }
            } else {
                XCTAssertNil(drawn, "bad stream \(i) draws nothing")
            }
            board.receive(Packet.draw(d).encoded())
            XCTAssertTrue(board.framebuffer == expected, "after bad stream \(i)")
        }
        XCTAssertTrue(expected != frame)
        board.receive(Packet.frameEnd(seq: 2).encoded())
        XCTAssertEqual(acks.last, .ack(seq: 2, errors: UInt16(bad.count)))
        XCTAssertEqual(board.stats.badDraws, bad.count)
        // The good one is drawn.
        board.receive(Packet.draw(DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: good)).encoded())
        XCTAssertEqual(board.framebuffer[rect.y * 320 + rect.x], 0xFFFF)
        XCTAssertEqual(board.framebuffer[(rect.maxY - 1) * 320 + rect.maxX - 1], 0xFFFF)
        XCTAssertEqual(board.framebuffer[rect.maxY * 320 + rect.x], frame[rect.maxY * 320 + rect.x])
    }

    /// INFO carries the capability as bit 3 of `encodings`; a board acting
    /// as older firmware leaves it out and refuses the encoding.
    func testCapabilityInInfo() {
        func info(_ configure: (VirtualBoard) -> Void) -> BoardInfo? {
            let board = VirtualBoard(uid: [1, 2, 3, 4, 5, 6])
            configure(board)
            var got: BoardInfo?
            var framer = PacketFramer()
            board.onSend = { data in
                for case .packet(.info(let i)) in framer.push(data) { got = i }
            }
            board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
            return got
        }
        let new = info { _ in }
        XCTAssertEqual(new?.encodings, 0b1111)
        XCTAssertEqual(new?.supports(.deflate565), true)
        XCTAssertEqual(new?.firmwareString, "0.5.0")
        let old = info { $0.supportsDeflate = false; $0.reportedFirmware = (0, 3, 2) }
        XCTAssertEqual(old?.encodings, 0b0111)
        XCTAssertEqual(old?.supports(.deflate565), false)
        XCTAssertEqual(old?.supports(.jpeg), true)
        XCTAssertEqual(info { $0.supportsDeflate = false; $0.supportsJPEG = false }?.encodings, 0b0011)
        XCTAssertEqual(PixelEncoding.deflate565.rawValue, 3)
        XCTAssertEqual(PixelEncoding.deflate565.description, "DEFLATE565")
    }

    /// A session sends DEFLATE565 only to a board that announced it: older
    /// firmware keeps getting RLE565, byte for byte what it got before, and
    /// the setting turns it off for a new board too.
    func testOldBoardNeverGetsDeflate() {
        let frames = Screens.frames(Gallery.all[0], count: 5)

        // A board that does not take DEFLATE565 counts every such DRAW as
        // bad, so its counter says whether one ever arrived.
        func run(supportsDeflate: Bool, allow: Bool = true) -> (board: VirtualBoard, session: BoardSession) {
            let board = VirtualBoard(uid: [1, 1, 1, 1, 1, 1])
            board.supportsDeflate = supportsDeflate
            if !supportsDeflate { board.reportedFirmware = (0, 3, 2) }
            let transport = board.makeTransport()
            let session = BoardSession(transport: transport)
            XCTAssertTrue(session.allowDeflate, "on unless a setting turns it off")
            session.allowDeflate = allow
            var sent = 0
            session.nextFrame = { _ in
                defer { sent += 1 }
                return sent < frames.count ? frames[sent] : nil
            }
            session.start()
            for _ in 0..<80 {
                transport.pump()
                session.tick()
                transport.pump()
            }
            XCTAssertEqual(session.state, .ready)
            XCTAssertGreaterThan(board.stats.frames, 0)
            XCTAssertEqual(board.stats.badDraws, 0, "the board refused nothing")
            XCTAssertTrue(board.framebuffer == Pixels.rgb565(frames.last!))
            return (board, session)
        }

        let old = run(supportsDeflate: false)
        XCTAssertFalse(old.session.encoder.allowDeflate)
        XCTAssertEqual(old.session.encoder.stats.deflateDraws, 0)
        XCTAssertGreaterThan(old.board.stats.draws, 0)
        XCTAssertEqual(old.session.info?.supports(.deflate565), false)

        let new = run(supportsDeflate: true)
        XCTAssertTrue(new.session.encoder.allowDeflate)
        XCTAssertGreaterThan(new.session.encoder.stats.deflateDraws, 0)
        XCTAssertLessThan(new.session.encoder.stats.losslessBytes * 2, old.session.encoder.stats.losslessBytes)

        let off = run(supportsDeflate: true, allow: false)
        XCTAssertEqual(off.session.encoder.stats.deflateDraws, 0)
        XCTAssertEqual(off.session.encoder.stats.losslessBytes, old.session.encoder.stats.losslessBytes)

        // And a board that does not take it counts a DEFLATE565 DRAW as bad.
        let board = VirtualBoard(uid: [2, 2, 2, 2, 2, 2])
        board.supportsDeflate = false
        board.receive(Packet.hello(version: Wire.protocolVersion).encoded())
        board.receive(deflateEncoder().encodeFrame(frames[0], seq: 1)!.bytes)
        XCTAssertGreaterThan(board.stats.badDraws, 0)
        XCTAssertEqual(board.stats.draws, 0)
    }

    /// The link model follows the same switch.
    func testLinkSimulatorModelsOlderFirmware() {
        let frame = Screens.frames(Gallery.all[0], count: 1)[0]
        let new = LinkSimulator(jpeg: false).run(seconds: 1, fps: 2) { $0 < 0.1 ? frame : nil }
        let old = LinkSimulator(jpeg: false, deflate: false).run(seconds: 1, fps: 2) { $0 < 0.1 ? frame : nil }
        XCTAssertEqual(old.firstFrameBytes, FrameEncoder.encodedSize(of: frame))
        XCTAssertEqual(new.firstFrameBytes, FrameEncoder.encodedSize(of: frame, deflate: true))
        XCTAssertEqual(old.stats.deflateDraws, 0)
        XCTAssertTrue(new.shown == Pixels.rgb565(frame) && old.shown == new.shown)
    }
}
