import Foundation
import GlanceCore
import GlanceProtocol

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Protocol tool: sizes, conformance streams, and talking to a real board.
//
//   glance-proto sizes [--frames N]                 encoded sizes of every gallery screen,
//                                                   with RLE565 only and with DEFLATE565
//   glance-proto timeline [--from PAGE] [--to PAGE] [--baud N] [--right] [--steps]
//                                                   a page slide and small updates on a modelled
//                                                   link: what the panel shows and when
//   glance-proto conformance --out DIR              write test streams for scripts/test-protocol.sh
//   glance-proto replay STREAM OUT.fb               feed a stream to a VirtualBoard, write its framebuffer
//   glance-proto monitor PORT [--seconds N] [--screen ID]
//                                                   handshake with a board, show a test screen,
//                                                   print INFO, logs, touches and buttons
//   glance-proto virtual PORT [--board 2432s024|2432s028]
//                                                   act as a board on a serial port (VirtualBoard),
//                                                   e.g. one end of a socat pty pair or a USB-serial loop;
//                                                   --board: the board its INFO names (default the 2.4")
//   glance-proto send PORT <packet...>              one-off packets for bring-up:
//       config KEY VALUE | reboot | rotate 0|1 | backlight N | led R G B | cal AX BX CX AY BY CY | bye
//   glance-proto wifi-board [options]               a stand-in board on Wi-Fi (docs/wireless.md)
//   glance-proto crypto                             crypto line oracle for firmware/host/crosscheck.py
//   glance-proto crypto-backend                     the library doing the Wi-Fi crypto here

var arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    let value = arguments[i + 1]
    arguments.removeSubrange(i...i + 1)
    return value
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let fixedDate = Date(timeIntervalSince1970: 1_796_646_480)

/// Renders `count` frames of a gallery screen through a Deck, as the app would.
func render(_ entry: Gallery.Entry, frames count: Int, fps: Double) -> [Bitmap] {
    let deck = Deck(screens: [entry.make()])
    return (0..<count).map { i in
        let t = 1 + Double(i) / fps
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.render(into: canvas, time: t, date: fixedDate.addingTimeInterval(t))
        return canvas.bitmap
    }
}

func kb(_ bytes: Int) -> String { String(format: "%.1f KB", Double(bytes) / 1000) }
func ms(_ bytes: Int) -> String { String(format: "%.0f ms", Wire.transferTime(bytes: bytes) * 1000) }

let command = arguments.isEmpty ? "help" : arguments.removeFirst()

switch command {
case "sizes":
    // Every gallery screen as a board with RLE565 only (firmware before
    // 0.4) and one with DEFLATE565 gets it: the full frame, the time it
    // takes on the link at 921600 and 2000000 baud, and the animated diffs.
    let count = Int(option("--frames") ?? "30") ?? 30
    func encoder(deflate: Bool) -> FrameEncoder {
        let e = FrameEncoder()
        e.allowDeflate = deflate
        return e
    }
    func at(_ baud: Int, _ bytes: Int) -> String { String(format: "%.0f ms", Double(bytes) * 10 / Double(baud) * 1000) }
    func both(_ rle: Int, _ deflate: Int) -> String {
        "\(kb(rle))\t\(kb(deflate))\t\(at(921_600, rle))\t\(at(921_600, deflate))\t\(at(2_000_000, rle))\t\(at(2_000_000, deflate))"
    }
    print("screen\tRLE565\tDEFLATE565\tRLE at 921600\tDEFLATE at 921600\tRLE at 2M\tDEFLATE at 2M\tdiff median RLE\tDEFLATE\tdiff max RLE\tDEFLATE")
    var totalRLE = 0, totalDeflate = 0
    var encodeSeconds: [Double] = []
    for entry in Gallery.all {
        let fps = Double(max(1, entry.make().framesPerSecond))
        let frames = render(entry, frames: count + 1, fps: fps)
        var full: [Int] = [], median: [Int] = [], worst: [Int] = []
        for deflate in [false, true] {
            let e = encoder(deflate: deflate)
            let started = Date()
            full.append(e.encodeFrame(frames[0], seq: 0)?.bytes.count ?? 0)
            if deflate { encodeSeconds.append(Date().timeIntervalSince(started)) }
            let diffs = frames.dropFirst().enumerated().map { e.encodeFrame($1, seq: UInt16($0 + 1))?.bytes.count ?? 0 }.sorted()
            median.append(diffs[diffs.count / 2])
            worst.append(diffs.last ?? 0)
        }
        totalRLE += full[0]
        totalDeflate += full[1]
        print("\(entry.id)\t\(both(full[0], full[1]))\t\(kb(median[0]))\t\(kb(median[1]))\t\(kb(worst[0]))\t\(kb(worst[1]))  (\(Int(fps)) fps)")
    }
    print("all \(Gallery.all.count) screens\t\(both(totalRLE, totalDeflate))\t\(String(format: "RLE / DEFLATE = %.2f", Double(totalRLE) / Double(max(1, totalDeflate))))")
    // A page swipe between the first two screens: every frame moves everything.
    if Gallery.all.count >= 2 {
        var totals: [Int] = [], largest: [Int] = []
        var frames = 0
        for deflate in [false, true] {
            let deck = Deck(screens: [Gallery.all[0].make(), Gallery.all[1].make()])
            let e = encoder(deflate: deflate)
            var sizes: [Int] = []
            for i in 0..<12 {
                let t = 1 + Double(i) / 30
                if i == 2 { deck.show(Gallery.all[1].id, at: t) }
                let canvas = Canvas(width: Display.width, height: Display.height)
                deck.render(into: canvas, time: t, date: fixedDate.addingTimeInterval(t))
                if let f = e.encodeFrame(canvas.bitmap, seq: UInt16(i)), i > 0 { sizes.append(f.bytes.count) }
            }
            totals.append(sizes.reduce(0, +))
            largest.append(sizes.max() ?? 0)
            frames = sizes.count
        }
        print("swipe \(Gallery.all[0].id)->\(Gallery.all[1].id), \(frames) frames\t\(both(totals[0], totals[1]))\tlargest frame\t\(both(largest[0], largest[1]))")
    }
    for (name, bitmap) in [("noise (worst case)", Conformance.noise(seed: 1)), ("flat colour", Bitmap(width: 320, height: 240, fill: .black))] {
        print("\(name)\t\(both(FrameEncoder.encodedSize(of: bitmap), FrameEncoder.encodedSize(of: bitmap, deflate: true)))")
    }
    encodeSeconds.sort()
    print(String(format: "encoding a full frame with DEFLATE565 on this machine: median %.1f ms, slowest %.1f ms", encodeSeconds[encodeSeconds.count / 2] * 1000, (encodeSeconds.last ?? 0) * 1000))

case "timeline":
    timelineCommand()

case "conformance":
    guard let out = option("--out") else { fail("usage: glance-proto conformance --out DIR") }
    try Conformance.write(to: URL(fileURLWithPath: out))

case "replay":
    guard arguments.count == 2 else { fail("usage: glance-proto replay STREAM OUT.fb") }
    let stream = try Data(contentsOf: URL(fileURLWithPath: arguments[0]))
    let board = VirtualBoard(uid: [0, 0, 0, 0, 0, 0])
    board.receive(stream)
    try Data(board.framebufferBytes).write(to: URL(fileURLWithPath: arguments[1]))
    print(board.stats.line)

case "monitor":
    #if os(Windows)
    fail("\(command) needs a POSIX serial port or terminal; on Windows, glanced flashes and lists boards and runs virtual ones")
    #else
    guard let path = arguments.first else { fail("usage: glance-proto monitor PORT [--seconds N] [--screen ID] [--fast]") }
    let seconds = Double(option("--seconds") ?? "0") ?? 0
    let screenID = option("--screen")
    let fast = arguments.contains("--fast")
    Monitor.run(port: path, seconds: seconds, screenID: screenID, fast: fast)
    #endif

case "virtual":
    #if os(Windows)
    fail("\(command) needs a POSIX serial port or terminal; on Windows, glanced flashes and lists boards and runs virtual ones")
    #else
    var board = BoardModel.esp32_2432S024
    if let name = option("--board") {
        guard let b = BoardModel(name: name) else { fail("unknown board \(name): 2432s024 (2.4\") or 2432s028 (2.8\")") }
        board = b
    }
    guard let path = arguments.first else { fail("usage: glance-proto virtual PORT [--board 2432s024|2432s028]") }
    Monitor.virtualBoard(port: path, board: board)
    #endif

case "wifi-board":
    #if os(Windows)
    fail("\(command) needs a POSIX serial port or terminal; on Windows, glanced flashes and lists boards and runs virtual ones")
    #else
    WifiBoardTool.run(&arguments)
    #endif

case "crypto":
    CryptoOracle.run()

case "crypto-backend":
    // The library behind the Wi-Fi link's crypto here, and whether it works.
    print(GlanceCrypto.backend + (GlanceCrypto.unavailableReason.map { " (unavailable: \($0))" } ?? ""))

case "send":
    #if os(Windows)
    fail("\(command) needs a POSIX serial port or terminal; on Windows, glanced flashes and lists boards and runs virtual ones")
    #else
    guard arguments.count >= 2 else { fail("usage: glance-proto send PORT config KEY VALUE | reboot | rotate 0|1 | ...") }
    let path = arguments.removeFirst()
    let packet = parsePacket(arguments)
    Monitor.send(port: path, packet: packet)
    #endif

default:
    print("""
    usage:
      glance-proto sizes [--frames N]
      glance-proto conformance --out DIR
      glance-proto replay STREAM OUT.fb
      glance-proto monitor PORT [--seconds N] [--screen ID]
      glance-proto virtual PORT [--board 2432s024|2432s028]
      glance-proto send PORT config KEY VALUE | reboot | rotate 0|1 | backlight N | led R G B | cal AX BX CX AY BY CY | bye
      glance-proto wifi-board [--help]           a stand-in board on Wi-Fi
      glance-proto crypto                        crypto oracle for firmware/host/crosscheck.py
      glance-proto crypto-backend                the library doing the Wi-Fi crypto here
    config keys: \(ConfigKey.allCases.map { "\($0.rawValue)=\($0)" }.joined(separator: " "))
    """)
}

func parsePacket(_ words: [String]) -> Packet {
    let n = words.dropFirst().map { Int($0) }
    func int(_ i: Int) -> Int {
        guard i < n.count, let v = n[i] else { fail("missing or bad number in: \(words.joined(separator: " "))") }
        return v
    }
    switch words[0] {
    case "config": return .config(key: UInt8(int(0)), value: Int32(int(1)))
    case "reboot": return .reboot
    case "bye": return .bye
    case "rotate": return .rotate(flipped: int(0) != 0)
    case "backlight": return .backlight(UInt8(clamping: int(0)))
    case "led": return .led(r: UInt8(clamping: int(0)), g: UInt8(clamping: int(1)), b: UInt8(clamping: int(2)))
    case "cal":
        return .touchCalibration(TouchCalibration(ax: Int32(int(0)), bx: Int32(int(1)), cx: Int32(int(2)),
                                                  ay: Int32(int(3)), by: Int32(int(4)), cy: Int32(int(5))))
    default: fail("unknown packet \(words[0])")
    }
}

// MARK: - Conformance streams

/// Byte streams for the conformance test. For each case NAME it writes
/// NAME.stream (host to device bytes), NAME.virtual.fb and NAME.virtual.stats
/// (what the Swift VirtualBoard makes of it) and, when the stream ends in a
/// known picture, NAME.expected.fb (the source bitmap in RGB565). The C
/// decoder must reproduce the .virtual files exactly and the .expected file.
enum Conformance {
    struct Case {
        var name: String
        var stream: [UInt8]
        var expected: Bitmap?
    }

    static func noise(seed: UInt64) -> Bitmap {
        var rng = SplitMix(seed)
        let b = Bitmap(width: Display.width, height: Display.height)
        for i in b.pixels.indices { b.pixels[i] = UInt32(truncatingIfNeeded: rng.next()) | 0xFF }
        return b
    }

    static func frameStream(_ frames: [Bitmap], encoder: FrameEncoder = FrameEncoder(), seq: inout UInt16) -> [UInt8] {
        var out = [UInt8]()
        for f in frames {
            seq &+= 1
            if let e = encoder.encodeFrame(f, seq: seq) { out += e.bytes }
        }
        return out
    }

    static func cases() -> [Case] {
        var cases: [Case] = []
        var seq: UInt16 = 0
        let hello = Packet.hello(version: 1).encoded()

        for entry in Gallery.all {
            let fps = Double(max(1, entry.make().framesPerSecond))
            let frames = render(entry, frames: 30, fps: fps)
            cases.append(Case(name: "full-\(entry.id)", stream: hello + frameStream([frames[0]], seq: &seq), expected: frames[0]))
            cases.append(Case(name: "anim-\(entry.id)", stream: hello + frameStream(frames, seq: &seq), expected: frames.last))
        }
        let base = render(Gallery.all[0], frames: 20, fps: 10)

        // Worst case for RLE: RAW bands everywhere.
        let n = noise(seed: 7)
        cases.append(Case(name: "noise", stream: frameStream([n], seq: &seq), expected: n))

        // Many small changes all over, single pixels in the corners.
        var rng = SplitMix(42)
        var sparse = [Bitmap(width: 320, height: 240, fill: Color(0x0A0F14))]
        for _ in 0..<25 {
            let next = sparse.last!.copy()
            for _ in 0..<Int(rng.next() % 30 + 1) {
                let x = Int(rng.next() % 320), y = Int(rng.next() % 240)
                let w = Int(rng.next() % 40 + 1), h = Int(rng.next() % 25 + 1)
                let c = Color(UInt32(truncatingIfNeeded: rng.next()) & 0xFFFFFF)
                for yy in y..<min(240, y + h) { for xx in x..<min(320, x + w) { next[xx, yy] = c } }
            }
            next[0, 0] = Color(UInt32(truncatingIfNeeded: rng.next()) & 0xFFFFFF)
            next[319, 239] = Color(UInt32(truncatingIfNeeded: rng.next()) & 0xFFFFFF)
            sparse.append(next)
        }
        cases.append(Case(name: "sparse", stream: frameStream(sparse, seq: &seq), expected: sparse.last))

        // Port opened mid-boot: ROM garbage, the firmware's text log, then the link.
        var boot: [UInt8] = (0..<300).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
        boot += Array("glance: boot 0.1.0\r\nglance: panel ST7789 id 858552\r\n".utf8)
        boot += [0, 0, 0, 0] + hello + frameStream(base, seq: &seq)
        cases.append(Case(name: "boot-noise", stream: boot, expected: base.last))

        // Bit flips in the middle of packets. Without recovery the two
        // decoders must still agree; with the host's full repaint after the
        // ACK reported errors, the picture is right again.
        let corrupt = damaged(frameStream(base, seq: &seq), every: 7, rng: &rng) { bytes, at, rng in
            bytes[at] ^= UInt8(truncatingIfNeeded: rng.next() % 255 + 1)
        }
        cases.append(Case(name: "corrupt", stream: corrupt, expected: nil))
        cases.append(Case(name: "corrupt-recovered", stream: corrupt + [0] + frameStream([base.last!], seq: &seq), expected: base.last))

        // Truncated packets: bytes cut from inside packets, and a run of
        // garbage longer than any packet.
        var truncated = damaged(frameStream(base, seq: &seq), every: 5, rng: &rng) { bytes, at, rng in
            let n = min(Int(rng.next() % 200 + 1), bytes.count - at - 1)
            bytes.removeSubrange(at..<at + max(0, n))
        }
        truncated += [UInt8](repeating: 0x41, count: Wire.maxEncoded + 100)
        cases.append(Case(name: "truncated", stream: truncated, expected: nil))
        cases.append(Case(name: "truncated-recovered", stream: truncated + [0] + frameStream([base.last!], seq: &seq), expected: base.last))

        // CRC-valid packets that must be refused or ignored.
        let picture = base[0]
        var bad = frameStream([picture], seq: &seq)
        let rejects: [Packet] = [
            .draw(DrawCommand(x: 319, y: 0, w: 2, h: 1, encoding: .raw565, data: [1, 2, 3, 4])),          // out of bounds
            .draw(DrawCommand(x: 0, y: 0, w: 2, h: 1, encoding: .raw565, data: [1, 2])),                  // short
            .draw(DrawCommand(x: 0, y: 0, w: 2, h: 1, encoding: .rle565, data: [0x81, 0xFF, 0xFF])),      // runs past w*h
            .draw(DrawCommand(x: 0, y: 0, w: 2, h: 1, encoding: .rle565, data: [0x00, 0xFF, 0xFF])),      // too few
            .draw(DrawCommand(x: 0, y: 0, w: 2, h: 2, encoding: .jpeg, data: [0xFF, 0xD8])),              // JPEG: no such mode
            .draw(DrawCommand(x: 0, y: 0, w: 0, h: 1, encoding: .raw565, data: [])),                      // empty
            .unknown(type: MessageType.draw, payload: [0, 0, 0]),                                          // too short
            .unknown(type: 0x55, payload: [1, 2, 3]),                                                     // unknown type
            .unknown(type: MessageType.frameEnd, payload: [1]),                                           // too short
            .backlight(10), .led(r: 1, g: 2, b: 3), .time(unix: 1, tzMinutes: 0),
        ]
        for p in rejects { bad += p.encoded() }
        bad += Packet.frameEnd(seq: 999).encoded()
        cases.append(Case(name: "malformed", stream: bad, expected: picture))

        cases += jpegCases(rng: &rng, seq: &seq)
        cases += deflateCases(rng: &rng, seq: &seq)
        cases += scrollCases(seq: &seq)
        return cases
    }

    // MARK: DEFLATE565

    /// A DEFLATE565 encoder, as a session has for firmware 0.4.
    static func deflateEncoder() -> FrameEncoder {
        let e = FrameEncoder()
        e.allowDeflate = true
        return e
    }

    /// Block type of a stream's first block: 0 stored, 1 fixed, 2 dynamic.
    static func firstBlockType(_ stream: [UInt8]) -> Int { Int(stream[0] >> 1) & 3 }

    /// Streams as a host sends to firmware 0.4: every gallery screen in full
    /// and animated, pictures whose streams are stored, fixed and dynamic
    /// blocks and whose matches run across the end of the board's 4 KB
    /// ring, and DEFLATE565 DRAWs that must be refused.
    static func deflateCases(rng: inout SplitMix, seq: inout UInt16) -> [Case] {
        var cases: [Case] = []
        let hello = Packet.hello(version: 1).encoded()
        func draw(_ data: [UInt8], _ rect: Rect) -> [UInt8] {
            Packet.draw(DrawCommand(x: rect.x, y: rect.y, w: rect.w, h: rect.h, encoding: .deflate565, data: data)).encoded()
        }
        func bytes(_ bitmap: Bitmap, _ rect: Rect) -> [UInt8] {
            let px = Pixels.rgb565(bitmap)
            var out: [UInt8] = []
            for y in rect.y..<rect.maxY {
                for x in rect.x..<rect.maxX { out.append(UInt8(px[y * bitmap.width + x] >> 8)); out.append(UInt8(px[y * bitmap.width + x] & 0xFF)) }
            }
            return out
        }

        for entry in Gallery.all {
            let fps = Double(max(1, entry.make().framesPerSecond))
            let frames = render(entry, frames: 30, fps: fps)
            cases.append(Case(name: "deflate-full-\(entry.id)", stream: hello + frameStream([frames[0]], encoder: deflateEncoder(), seq: &seq), expected: frames[0]))
            cases.append(Case(name: "deflate-anim-\(entry.id)", stream: hello + frameStream(frames, encoder: deflateEncoder(), seq: &seq), expected: frames.last))
        }

        // Noise does not compress: RAW565 bands, as without DEFLATE.
        let n = noise(seed: 11)
        cases.append(Case(name: "deflate-noise", stream: frameStream([n], encoder: deflateEncoder(), seq: &seq), expected: n))

        // Small changes all over: each rectangle in whichever form is smaller.
        var sparse = [Bitmap(width: 320, height: 240, fill: Color(0x0A0F14))]
        for _ in 0..<25 {
            let next = sparse.last!.copy()
            for _ in 0..<Int(rng.next() % 30 + 1) {
                let x = Int(rng.next() % 320), y = Int(rng.next() % 240)
                let w = Int(rng.next() % 40 + 1), h = Int(rng.next() % 25 + 1)
                let c = Color(UInt32(truncatingIfNeeded: rng.next()) & 0xFFFFFF)
                let d = Color(UInt32(truncatingIfNeeded: rng.next()) & 0xFFFFFF)
                for yy in y..<min(240, y + h) { for xx in x..<min(320, x + w) { next[xx, yy] = (xx ^ yy) & 4 == 0 ? c : d } }
            }
            next[0, 0] = Color(UInt32(truncatingIfNeeded: rng.next()) & 0xFFFFFF)
            next[319, 239] = Color(UInt32(truncatingIfNeeded: rng.next()) & 0xFFFFFF)
            sparse.append(next)
        }
        cases.append(Case(name: "deflate-sparse", stream: frameStream(sparse, encoder: deflateEncoder(), seq: &seq), expected: sparse.last))

        // Hand-fed DRAWs over a known picture, at least one per block type.
        let base = render(Gallery.all[0], frames: 1, fps: 1)[0]
        let full = Rect(0, 0, 320, 240)
        let deflater = Deflater()
        var blocks = hello + frameStream([base], seq: &seq)
        let picture = base.copy()
        func paint(_ rect: Rect, _ color: (Int, Int) -> Color) {
            for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX { picture[x, y] = color(x, y) } }
        }
        var seen = Set<Int>()
        // Dynamic: a whole screen of stripes with a period of 7 pixels and
        // a slow drift, so distances and lengths vary.
        paint(full) { x, y in Color(UInt32((x + y / 3) % 7) * 0x24_10_08 + UInt32(y / 40) * 0x00_20_00) }
        var stream = deflater.deflate(bytes(picture, full))
        precondition(stream.count <= Wire.maxPayload - Wire.drawHeader, "the striped screen must fit one packet")
        seen.insert(firstBlockType(stream))
        blocks += draw(stream, full)
        // Fixed: a few pixels.
        let small = Rect(300, 200, 5, 3)
        paint(small) { x, _ in Color(x % 2 == 0 ? 0xFF8000 : 0x0080FF) }
        stream = deflater.deflate(bytes(picture, small))
        seen.insert(firstBlockType(stream))
        blocks += draw(stream, small)
        // Stored: zlib at level 0, and noise at level 9.
        let band = Rect(16, 100, 250, 5)
        paint(band) { x, y in Color(UInt32(truncatingIfNeeded: (x &* 2_654_435_761) ^ (y &* 40_503)) & 0xFFFFFF) }
        stream = Deflater(level: 0).deflate(bytes(picture, band))
        seen.insert(firstBlockType(stream))
        blocks += draw(stream, band)
        let grain = Rect(40, 20, 100, 6)
        var grainRNG = SplitMix(99)
        paint(grain) { _, _ in Color(UInt32(truncatingIfNeeded: grainRNG.next()) & 0xFFFFFF) }
        stream = deflater.deflate(bytes(picture, grain))
        seen.insert(firstBlockType(stream))
        blocks += draw(stream, grain)
        precondition(seen == [0, 1, 2], "streams of every block type are needed, got \(seen)")
        seq &+= 1
        blocks += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "deflate-blocks", stream: blocks, expected: picture))

        // Large DRAWs, which go round the board's 4 KB ring many times: a
        // flat screen (one run of overlapping matches), then rectangles
        // whose rows repeat three rows up, so that a match's source and
        // target meet the ring's end at ever different places. The last
        // one repeats noise 3570 bytes back, close to the furthest zlib
        // reaches with this window (3834).
        let flat = Bitmap(width: 320, height: 240, fill: Color(0x123456))
        var ring = hello + draw(deflater.deflate(bytes(flat, full)), full)
        func add(_ rect: Rect, _ color: (Int, Int) -> Color) {
            for y in rect.y..<rect.maxY { for x in rect.x..<rect.maxX { flat[x, y] = color(x, y) } }
            let s = deflater.deflate(bytes(flat, rect))
            precondition(s.count <= Wire.maxPayload - Wire.drawHeader, "\(rect) must fit one packet")
            ring += draw(s, rect)
        }
        for (i, w) in [89, 64, 137, 317].enumerated() {
            add(Rect(i, i * 40, w, 40)) { x, y in Color(UInt32((x * 37 + (y % 3) * 11) % 251) * 0x01_02_03) }
        }
        add(Rect(60, 170, 255, 70)) { x, y in
            Color(UInt32(truncatingIfNeeded: UInt64(x + 1) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(y % 7) &* 0xC2B2_AE3D_27D4_EB4F) >> 8)
        }
        seq &+= 1
        ring += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "deflate-ring", stream: ring, expected: flat))

        // DEFLATE565 DRAWs the board counts as bad, over a known picture.
        // Firmware 0.5 draws while it inflates, so a stream may have put
        // whole 4096-byte windows on the panel before its fault shows.
        // These either fail before their first window is full or (a byte
        // too many, a row less) fill one with the pixels already there.
        let rect = Rect(20, 30, 64, 32)
        let good = deflater.deflate(bytes(base, rect))
        var bad = hello + frameStream([base], seq: &seq)
        var type3 = good; type3[0] |= 0x06
        var far: [UInt8] = []
        var farRNG = SplitMix(5)
        // Repeats 2500 pixels back: a 32 KB window finds them, the board's
        // 4 KB of history does not hold them. (Sixteen values only, so the
        // part that does not repeat still fits a packet.)
        for i in 0..<(100 * 60 * 2) { far.append(i < 5000 ? UInt8(farRNG.next() % 16) * 17 : far[i - 5000]) }
        let farStream = Deflater(windowBits: 15).deflate(far)
        precondition(Inflate.inflate(farStream, count: far.count) == nil && farStream.count <= Wire.maxPayload - Wire.drawHeader)
        bad += draw(Array(good.dropLast()), rect)                      // a byte short
        bad += draw(good + [0x00], rect)                               // a byte too many
        bad += draw(good, Rect(20, 30, 64, 31))                        // a row more than asked for
        bad += draw(good, Rect(20, 30, 64, 33))                        // a row less
        bad += draw(good, Rect(20, 30, 63, 32))                        // other width
        bad += draw(type3, rect)                                       // block type 3
        bad += draw([], rect)                                          // no data
        bad += draw([0x01, 0x02, 0x00, 0xFD, 0xFE, 0x00, 0x00], Rect(0, 0, 1, 1))  // stored block, wrong length check
        bad += draw(good, Rect(300, 30, 64, 32))                       // out of bounds
        bad += draw(Array(good.prefix(good.count / 2)), rect)          // cut in half
        seq &+= 1
        bad += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "deflate-rejects", stream: bad, expected: base))
        // A match that reaches beyond the window comes after 5000 bytes of
        // new pixels: the first window of those is drawn (2048 pixels),
        // the DRAW is counted, and the host's repaint puts it right.
        var beyond = hello + frameStream([base], seq: &seq) + draw(farStream, Rect(0, 0, 100, 60))
        seq &+= 1
        beyond += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "deflate-far-match", stream: beyond, expected: nil))
        cases.append(Case(name: "deflate-far-match-repaired", stream: beyond + frameStream([base], encoder: deflateEncoder(), seq: &seq), expected: base))

        // Random damage inside DEFLATE565 packets (the CRC is made after
        // it): each must be refused or drawn identically by both decoders.
        var damaged: [UInt8] = []
        let sources: [(Rect, [UInt8])] = [(rect, good), (small, deflater.deflate(bytes(picture, small))),
                                          (band, Deflater(level: 0).deflate(bytes(picture, band))),
                                          (Rect(0, 0, 320, 40), deflater.deflate(bytes(base, Rect(0, 0, 320, 40))))]
        for i in 0..<400 {
            var (r, d) = sources[i % sources.count]
            let edits = Int(rng.next() % 3) + 1
            for _ in 0..<edits {
                // Half of the damage in the first bytes, where the tables are.
                let span = rng.next() % 2 == 0 ? min(d.count, 40) : d.count
                let at = Int(rng.next() % UInt64(span))
                if i % 3 == 0 { d[at] ^= UInt8(1 << (rng.next() % 8)) } else { d[at] = UInt8(truncatingIfNeeded: rng.next()) }
            }
            if i % 7 == 0 { d.removeLast(Int(rng.next() % 4) + 1) }
            if i % 11 == 0 { r = Rect(r.x, r.y, r.w, max(1, r.h - 1)) }
            damaged += draw(d, r)
        }
        seq &+= 1
        damaged += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "deflate-damaged", stream: hello + frameStream([base], seq: &seq) + damaged, expected: nil))

        // Bit flips on the line: the CRC drops those packets, the host's
        // full repaint puts the picture right.
        let frames = render(Gallery.all[0], frames: 20, fps: 10)
        let corrupt = self.damaged(frameStream(frames, encoder: deflateEncoder(), seq: &seq), every: 3, rng: &rng) { bytes, at, rng in
            bytes[at] ^= UInt8(truncatingIfNeeded: rng.next() % 255 + 1)
        }
        cases.append(Case(name: "deflate-corrupt-recovered", stream: corrupt + [0] + frameStream([frames.last!], encoder: deflateEncoder(), seq: &seq), expected: frames.last))
        return cases
    }

    /// DEFLATE565 DRAWs of the conformance streams as seeds for fuzzing and
    /// for timing the C decoder: "W H\n" then the DRAW's data. `full` are
    /// the DRAWs of whole screens, `other` a sample of the rest.
    static func deflateCorpus(_ cases: [Case]) -> (full: [[UInt8]], other: [[UInt8]]) {
        var full: [[UInt8]] = [], other: [[UInt8]] = []
        var seen = Set<[UInt8]>()
        for c in cases where c.name.hasPrefix("deflate") {
            var framer = PacketFramer()
            for event in framer.push(c.stream) {
                guard case .packet(.draw(let d)) = event, d.encoding == .deflate565, seen.insert(d.data).inserted else { continue }
                let seed = Array("\(d.w) \(d.h)\n".utf8) + d.data
                if c.name.hasPrefix("deflate-full") { full.append(seed) } else if other.count < 300, Pixels.validate(d) { other.append(seed) }
            }
        }
        return (full, other)
    }

    // MARK: JPEG

    /// A photograph-like picture: smooth shapes, texture and grain.
    static func photo(width: Int = Display.width, height: Int = Display.height, seed: UInt64, shift: Double = 0) -> Bitmap {
        var rng = SplitMix(seed)
        let b = Bitmap(width: width, height: height)
        let k = Double(seed % 7 + 3)
        for y in 0..<height {
            for x in 0..<width {
                let grain = Double(Int(rng.next() >> 59)) - 16
                let fx = Double(x) + shift, fy = Double(y)
                func c(_ v: Double) -> UInt32 { UInt32(max(0, min(255, v))) }
                let r = c(128 + 100 * sin(fx / (5 * k) + fy / 41) + grain)
                let g = c(120 + 80 * cos(fx / 31 - fy / (4 * k)) + 50 * sin(fx * fy / 700) + grain)
                let bl = c(110 + 110 * sin((fx + fy) / 50 + k) + grain)
                b.pixels[y * width + x] = r << 24 | g << 16 | bl << 8 | 0xFF
            }
        }
        return b
    }

    /// Streams with JPEG regions, as a host sends to firmware 0.2: photos,
    /// moving pictures at changing quality in both modes, refinements, odd
    /// band sizes at the screen edges, and JPEG DRAWs that must be refused.
    static func jpegCases(rng: inout SplitMix, seq: inout UInt16) -> [Case] {
        var cases: [Case] = []
        let hello = Packet.hello(version: 1).encoded()
        func lossyEncoder() -> FrameEncoder {
            let e = FrameEncoder()
            e.allowJPEG = true
            return e
        }

        // A full-screen photo, then the same picture refined.
        let still = photo(seed: 1)
        still.photoRegions = [Rect(0, 0, 320, 240)]
        var encoder = lossyEncoder()
        seq &+= 1
        var stream = hello + encoder.encodeFrame(still, seq: seq, time: 0)!.bytes
        cases.append(Case(name: "jpeg-photo", stream: stream, expected: nil))
        var t = 1.0
        while true {
            seq &+= 1
            guard let r = encoder.refinementFrame(seq: seq, time: t) else { break }
            stream += r.bytes
            t += 0.1
        }
        cases.append(Case(name: "jpeg-refined", stream: stream, expected: nil))

        // A UI page with a photo inset, a caption over it, and the photo
        // replaced by flat UI at the end: everything exact again.
        let ui = render(Gallery.all[0], frames: 1, fps: 1)[0]
        var mixed: [Bitmap] = []
        for i in 0..<8 {
            let c = Canvas(width: Display.width, height: Display.height)
            c.draw(ui, at: Point(0, 0))
            let inset = photo(width: 200 - i * 8, height: 150, seed: UInt64(10 + i))
            c.draw(inset, at: Point(37 + i * 3, 41))
            c.markPhoto(Rect(37 + i * 3, 41, inset.width, inset.height))
            c.fill(Rect(40, 170, 120, 14), .black)
            c.markExact(Rect(40, 170, 120, 14))
            mixed.append(c.bitmap)
        }
        encoder = lossyEncoder()
        var frames = frameStream(mixed, encoder: encoder, seq: &seq)
        cases.append(Case(name: "jpeg-inset", stream: hello + frames, expected: nil))
        frames += frameStream([ui], encoder: encoder, seq: &seq)
        cases.append(Case(name: "jpeg-inset-cleared", stream: hello + frames, expected: ui))

        // Moving pictures: quality and mode change from frame to frame.
        encoder = lossyEncoder()
        var video: [UInt8] = hello
        for i in 0..<24 {
            let f = photo(seed: UInt64(100 + i / 6), shift: Double(i) * 7)
            f.photoRegions = [Rect(0, 0, 320, 240)]
            encoder.lossy.quality = [5, 30, 55, 70, 85, 100][i % 6]
            encoder.lossy.mode = i % 4 < 2 ? .subsampled : .full
            seq &+= 1
            if let e = encoder.encodeFrame(f, seq: seq, time: Double(i) / 10) { video += e.bytes }
        }
        cases.append(Case(name: "jpeg-video", stream: video, expected: nil))

        // A real photograph (the site's desk picture) panned across the
        // screen, when the repository is at hand.
        let desk = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../docs/site/media/desk.jpg").standardizedFileURL
        if let data = try? Data(contentsOf: desk), let picture = JPEGDecoder.decodeFile([UInt8](data)) {
            let big = picture.scaled(width: 480, height: 320)
            encoder = lossyEncoder()
            var pan: [Bitmap] = []
            for i in 0..<16 {
                let f = big.cropped(Rect(i * 10, i * 5, 320, 240))
                f.photoRegions = [Rect(0, 0, 320, 240)]
                pan.append(f)
            }
            cases.append(Case(name: "jpeg-desk-pan", stream: hello + frameStream(pan, encoder: encoder, seq: &seq), expected: nil))
        }

        // Hand-cut bands: odd sizes, screen edges, every quality, both modes.
        var bands: [UInt8] = hello
        let src = photo(seed: 3)
        let rects = [Rect(313, 0, 7, 240), Rect(0, 233, 320, 7), Rect(1, 1, 1, 1), Rect(100, 50, 17, 33),
                     Rect(0, 0, 128, 128), Rect(200, 100, 120, 136), Rect(5, 150, 3, 90)]
        for (i, r) in rects.enumerated() {
            for mode in JPEG.Mode.allCases {
                let q = 1 + (i * 37 + Int(mode.rawValue) * 50) % 100
                let c = JPEGEncoder.transform(pixels: src.pixels, stride: 320, rect: r, mode: mode, lumaQuality: q, chromaQuality: 101 - q)
                let data = JPEG.wire(mode: mode, lumaQuality: q, chromaQuality: 101 - q, scan: JPEGEncoder.scan(c))
                if data.count + Wire.drawHeader <= Wire.maxPayload {
                    bands += Packet.draw(DrawCommand(x: r.x, y: r.y, w: r.w, h: r.h, encoding: .jpeg, data: data)).encoded()
                }
            }
        }
        seq &+= 1
        bands += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "jpeg-bands", stream: bands, expected: nil))

        // JPEG DRAWs that must be refused whole, over a known picture.
        let picture = render(Gallery.all[1], frames: 1, fps: 1)[0]
        var bad = hello + frameStream([picture], encoder: FrameEncoder(), seq: &seq)
        let good = JPEGEncoder.transform(pixels: src.pixels, stride: 320, rect: Rect(0, 0, 64, 32), mode: .subsampled, lumaQuality: 60, chromaQuality: 60)
        let data = JPEG.wire(mode: .subsampled, lumaQuality: 60, chromaQuality: 60, scan: JPEGEncoder.scan(good))
        func draw(_ d: [UInt8], w: Int = 64, h: Int = 32, x: Int = 0, y: Int = 0) -> [UInt8] {
            Packet.draw(DrawCommand(x: x, y: y, w: w, h: h, encoding: .jpeg, data: d)).encoded()
        }
        var stuffedFF = data
        stuffedFF.insert(0xFF, at: data.count / 2)  // 0xFF not followed by 0x00
        var badMode = data; badMode[0] = 2
        var q0 = data; q0[1] = 0
        var q101 = data; q101[2] = 101
        bad += draw(Array(data.dropLast()))                   // a byte short
        bad += draw(data + [0x00])                            // a byte too many
        bad += draw(stuffedFF)                                // marker in the scan
        bad += draw(badMode)
        bad += draw(q0)
        bad += draw(q101)
        bad += draw(Array(data.prefix(3)))                    // header only
        bad += draw(data, w: 64, h: 16)                       // wrong size: one MCU row, data for two
        bad += draw(data, w: 64, h: 257)                      // more than 16384 pixels
        bad += draw(data, x: 300)                             // out of bounds
        seq &+= 1
        bad += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "jpeg-rejects", stream: bad, expected: picture))

        // Random damage inside JPEG packets: whatever still passes the CRC
        // must be refused or drawn identically by both decoders.
        var flipped: [UInt8] = []
        for i in 0..<200 {
            var d = data
            let n = Int(rng.next() % 4) + 1
            for _ in 0..<n {
                let at = Int(rng.next() % UInt64(d.count - 3)) + 3
                if i % 3 == 0 { d[at] ^= UInt8(1 << (rng.next() % 8)) } else { d[at] = UInt8(truncatingIfNeeded: rng.next()) }
            }
            flipped += draw(d, x: Int(rng.next() % 256), y: Int(rng.next() % 208))
        }
        seq &+= 1
        flipped += Packet.frameEnd(seq: seq).encoded()
        cases.append(Case(name: "jpeg-damaged", stream: hello + flipped, expected: nil))
        let corrupt = damaged(video, every: 3, rng: &rng) { bytes, at, rng in
            bytes[at] ^= UInt8(truncatingIfNeeded: rng.next() % 255 + 1)
        }
        let clean = photo(seed: 9)
        cases.append(Case(name: "jpeg-corrupt-recovered", stream: corrupt + [0] + frameStream([clean], encoder: FrameEncoder(), seq: &seq), expected: clean))
        return cases
    }

    /// Every JPEG DRAW in the conformance streams as a fuzzing seed:
    /// "W H\n" then the DRAW's data.
    static func jpegCorpus(_ cases: [Case]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var framer = PacketFramer()
        for c in cases where c.name.hasPrefix("jpeg") {
            for event in framer.push(c.stream) {
                if case .packet(.draw(let d)) = event, d.encoding == .jpeg {
                    out.append(Array("\(d.w) \(d.h)\n".utf8) + d.data)
                }
            }
        }
        return out
    }

    /// JFIF files from the Swift encoder at several sizes, qualities and
    /// modes, with the Swift decoder's pixels; the C decoder must match.
    static func jfifCases() -> [(name: String, file: [UInt8], pixels: Bitmap)] {
        var out: [(String, [UInt8], Bitmap)] = []
        for (i, size) in [(1, 1), (7, 9), (16, 16), (33, 17), (97, 61), (320, 240)].enumerated() {
            for mode in JPEG.Mode.allCases {
                let q = [10, 50, 75, 90, 100, 35][i]
                let file = JPEGEncoder.jfif(photo(width: size.0, height: size.1, seed: UInt64(i)), quality: q, mode: mode)
                guard let decoded = JPEGDecoder.decodeFile(file) else { continue }
                out.append(("jfif-\(size.0)x\(size.1)-q\(q)-\(mode == .full ? "444" : "420")", file, decoded))
            }
        }
        return out
    }

    /// Applies `damage` at a random spot inside every `every`th packet.
    static func damaged(_ stream: [UInt8], every: Int, rng: inout SplitMix,
                        _ damage: (inout [UInt8], Int, inout SplitMix) -> Void) -> [UInt8] {
        var packets: [[UInt8]] = []
        var current: [UInt8] = []
        for b in stream {
            current.append(b)
            if b == 0 { packets.append(current); current = [] }
        }
        var out = [UInt8]()
        for (i, var p) in packets.enumerated() {
            if i % every == every - 1, p.count > 3 {
                damage(&p, Int(rng.next() % UInt64(p.count - 2)) + 1, &rng)
            }
            out += p
        }
        return out + current
    }

    static func write(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var names: [String] = []
        let all = cases()
        for c in all {
            let board = VirtualBoard(uid: [0, 0, 0, 0, 0, 0])
            board.receive(c.stream)
            try Data(c.stream).write(to: dir.appendingPathComponent("\(c.name).stream"))
            try Data(board.framebufferBytes).write(to: dir.appendingPathComponent("\(c.name).virtual.fb"))
            try Data((board.stats.line + "\n").utf8).write(to: dir.appendingPathComponent("\(c.name).virtual.stats"))
            if let e = c.expected {
                try Data(Pixels.bigEndianBytes(Pixels.rgb565(e))).write(to: dir.appendingPathComponent("\(c.name).expected.fb"))
            }
            names.append(c.name)
            print("\(c.name)\t\(c.stream.count) bytes\t\(board.stats.line)")
        }
        try Data((names.joined(separator: "\n") + "\n").utf8).write(to: dir.appendingPathComponent("cases.txt"))

        let corpus = dir.appendingPathComponent("corpus")
        try FileManager.default.createDirectory(at: corpus, withIntermediateDirectories: true)
        for (i, seed) in jpegCorpus(all).enumerated() {
            try Data(seed).write(to: corpus.appendingPathComponent(String(format: "seed-%04d", i)))
        }
        let deflate = deflateCorpus(all)
        for (i, seed) in deflate.full.enumerated() {
            try Data(seed).write(to: corpus.appendingPathComponent(String(format: "deflate-full-%04d", i)))
        }
        for (i, seed) in deflate.other.enumerated() {
            try Data(seed).write(to: corpus.appendingPathComponent(String(format: "deflate-other-%04d", i)))
        }
        var jfif: [String] = []
        for c in jfifCases() {
            try Data(c.file).write(to: dir.appendingPathComponent("\(c.name).jpg"))
            let fb = Array("\(c.pixels.width) \(c.pixels.height)\n".utf8) + Pixels.bigEndianBytes(Pixels.rgb565(c.pixels))
            try Data(fb).write(to: dir.appendingPathComponent("\(c.name).swift.fb"))
            jfif.append(c.name)
        }
        try Data((jfif.joined(separator: "\n") + "\n").utf8).write(to: dir.appendingPathComponent("jfif.txt"))
    }
}

/// Small deterministic RNG so conformance streams are identical on every run.
struct SplitMix {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

#if !os(Windows)
// MARK: - Talking to a real board

/// A minimal POSIX serial port at 921600 8N1, for bring-up without the app.
final class SerialPort: BaudSwitchable {
    var onReceive: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    let fd: Int32
    private(set) var baudRate = Wire.baudRate
    private var source: DispatchSourceRead?

    init(path: String, queue: DispatchQueue) throws {
        fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        t.c_cflag &= ~tcflag_t(CSTOPB | PARENB)
        #if canImport(Glibc)
        cfsetispeed(&t, speed_t(B921600))
        cfsetospeed(&t, speed_t(B921600))
        tcsetattr(fd, TCSANOW, &t)
        #else
        tcsetattr(fd, TCSANOW, &t)
        var speed = speed_t(Wire.baudRate)
        _ = ioctl(fd, 0x8008_5402, &speed) // IOSSIOSPEED: non-standard rates on macOS
        #endif
        let fd = self.fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 16384)
            let n = read(fd, &buffer, buffer.count)
            if n > 0 { self?.onReceive?(Data(buffer[0..<n])) }
            else if n == 0 { self?.close() }
        }
        source.resume()
        self.source = source
    }

    /// 921600, 1500000 and 2000000 are standard rates on Linux; macOS takes
    /// any rate through IOSSIOSPEED.
    func setBaudRate(_ rate: Int) throws {
        tcdrain(fd)
        #if canImport(Glibc)
        let codes: [Int: speed_t] = [115_200: speed_t(B115200), 230_400: speed_t(B230400), 460_800: speed_t(B460800),
                                     921_600: speed_t(B921600), 1_000_000: speed_t(B1000000), 1_500_000: speed_t(B1500000), 2_000_000: speed_t(B2000000)]
        guard let code = codes[rate] else { throw POSIXError(.EINVAL) }
        var t = termios()
        tcgetattr(fd, &t)
        cfsetispeed(&t, speed_t(code))
        cfsetospeed(&t, speed_t(code))
        guard tcsetattr(fd, TCSANOW, &t) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        #else
        var speed = speed_t(rate)
        guard ioctl(fd, 0x8008_5402, &speed) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        #endif
        baudRate = rate
    }

    func write(_ data: Data) {
        // Blocking writes are fine for a CLI; the kernel buffer drains at line rate.
        var offset = 0
        let bytes = [UInt8](data)
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { Glance_write(fd, $0.baseAddress, $0.count) }
            if n > 0 { offset += n } else if errno == EAGAIN { usleep(1000) } else { return }
        }
    }

    func close() {
        guard let source else { return }
        self.source = nil
        source.cancel()
        Glance_close(fd)
        onClose?(nil)
    }
}

func Glance_write(_ fd: Int32, _ p: UnsafeRawPointer?, _ n: Int) -> Int { write(fd, p, n) }
func Glance_close(_ fd: Int32) { _ = close(fd) }

enum Monitor {
    static func run(port: String, seconds: Double, screenID: String?, fast: Bool = false) {
        let queue = DispatchQueue(label: "glance-proto.monitor")
        let serial: SerialPort
        do { serial = try SerialPort(path: port, queue: queue) } catch { fail("cannot open \(port): \(error)") }
        let start = ProcessInfo.processInfo.systemUptime
        let clock = { ProcessInfo.processInfo.systemUptime - start }
        let session = BoardSession(transport: serial, queue: queue, clock: clock)
        // --fast: try 2 Mbaud then 1.5 Mbaud after the handshake (protocol.md section 9).
        if fast { session.fasterRates = [2_000_000, 1_500_000] }
        let entry = screenID.flatMap(Gallery.entry)
        let deck = entry.map { Deck(screens: [$0.make()]) }
        var touches: [Point] = []
        var dirty = true
        session.nextFrame = { now in
            if let deck {
                guard deck.needsFrame(at: now) else { return nil }
                let canvas = Canvas(width: 320, height: 240)
                deck.render(into: canvas, time: now)
                return canvas.bitmap
            }
            guard dirty else { return nil }
            dirty = false
            return TestPattern.draw(info: session.info, touches: touches)
        }
        session.onInfo = { info in
            print("INFO protocol \(info.protocolVersion) firmware \(info.firmwareString) board \(info.boardModel?.model ?? "\(info.board)") panel \(info.panelKind.map { "\($0)" } ?? "\(info.panel)") id \(String(format: "%06x", info.panelID)) touch \(info.touchKind.map { "\($0)" } ?? "\(info.touch)") uid \(info.uidString) flags \(String(info.flags.rawValue, radix: 2)) heap \(info.freeHeap) uptime \(info.uptimeMs) ms reset \(info.resetReason)")
            dirty = true
        }
        session.onLog = { print("LOG \($0)") }
        session.onStateChange = { print("STATE \($0)") }
        session.onTouch = { e in
            print("TOUCH \(e.phase) \(e.point.x),\(e.point.y)")
            if let deck { deck.handle(e) } else {
                touches.append(e.point)
                if touches.count > 200 { touches.removeFirst(touches.count - 200) }
                dirty = true
            }
        }
        session.onButton = { id, event in print("BUTTON \(id) \(event)") }
        session.onLight = { print("LIGHT \($0)") }
        queue.async { session.start() }
        if seconds > 0 {
            queue.asyncAfter(deadline: .now() + seconds) {
                let s = session.stats
                print("STATS frames \(s.framesSent) acks \(s.acks) full \(s.fullFrames) bytes \(s.bytesSent) timeouts \(s.timeouts) rx errors \(s.rxErrors) board errors \(s.boardErrors) line \(session.lineRate) baud (switches \(s.speedSwitches), fallbacks \(s.speedFallbacks))")
                session.close()
                exit(s.acks > 0 ? 0 : 1)
            }
        }
        dispatchMain()
    }

    static func virtualBoard(port: String, board model: BoardModel) {
        let queue = DispatchQueue(label: "glance-proto.virtual")
        let serial: SerialPort
        do { serial = try SerialPort(path: port, queue: queue) } catch { fail("cannot open \(port): \(error)") }
        let board = VirtualBoard()
        board.reportedBoard = model
        board.onSend = { serial.write($0) }
        serial.onReceive = { board.receive($0) }
        var lastStats = board.stats
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler {
            board.tick()
            let s = board.stats
            if s.frames != lastStats.frames || s.errors != lastStats.errors {
                print("virtual board: \(s.line) idle \(board.isIdle)")
                lastStats = s
            }
        }
        timer.resume()
        queue.async { board.boot() }
        print("virtual \(model.displayName) on \(port)")
        withExtendedLifetime(timer) { dispatchMain() }
    }

    static func send(port: String, packet: Packet) {
        let queue = DispatchQueue(label: "glance-proto.send")
        let serial: SerialPort
        do { serial = try SerialPort(path: port, queue: queue) } catch { fail("cannot open \(port): \(error)") }
        var framer = PacketFramer()
        serial.onReceive = { data in
            for event in framer.push(data) {
                switch event {
                case .packet(.log(_, let text)): print("LOG \(text)")
                case .packet(.info(let info)): print("INFO firmware \(info.firmwareString) uid \(info.uidString)")
                case .text(let t): print(t)
                default: break
                }
            }
        }
        // Wait out a possible reset caused by opening the port.
        queue.asyncAfter(deadline: .now() + 2) {
            serial.write(Data([0, 0, 0, 0] + packet.encoded()))
            print("sent \(packet.type == MessageType.config ? "config" : String(format: "0x%02x", packet.type))")
        }
        queue.asyncAfter(deadline: .now() + 3) { serial.close(); exit(0) }
        dispatchMain()
    }
}

/// Bring-up screen: colour bars with labels (to check colour order and
/// inversion), a border (to check offsets) and the touches so far.
#endif

enum TestPattern {
    static func draw(info: BoardInfo?, touches: [Point]) -> Bitmap {
        let context = RenderContext()
        let canvas = Canvas(width: 320, height: 240, fill: Color(0x05080C))
        let fonts = context.fonts
        let bars: [(String, Color)] = [("RED", Color(0xFF0000)), ("GREEN", Color(0x00FF00)), ("BLUE", Color(0x0000FF)),
                                       ("WHITE", Color(0xFFFFFF)), ("CYAN", Color(0x00F0FF))]
        for (i, bar) in bars.enumerated() {
            let r = Rect(10 + i * 60, 10, 58, 50)
            canvas.fill(r, bar.1)
            _ = canvas.text(bar.0, at: Point(r.midX, 64), font: fonts.small, context.theme.text, align: .center)
        }
        canvas.stroke(Rect(0, 0, 320, 240), Color(0xFF00FF))
        if let info {
            _ = canvas.text("FW \(info.firmwareString)  \(info.panelKind.map { "\($0)" } ?? "?")  TOUCH \(info.touchKind.map { "\($0)" } ?? "?")".uppercased(),
                            at: Point(10, 86), font: fonts.small, context.theme.accent)
            _ = canvas.text(info.uidString, at: Point(10, 102), font: fonts.small, context.theme.textDim)
        }
        _ = canvas.text("TOUCH ANYWHERE", at: Point(160, 200), font: fonts.label, context.theme.textDim, align: .center)
        for p in touches { canvas.fillCircle(center: p, radius: 2, context.theme.accent) }
        return canvas.bitmap
    }
}
