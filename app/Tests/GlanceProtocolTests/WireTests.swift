import Foundation
import GlanceCore
import XCTest

@testable import GlanceProtocol

final class WireTests: XCTestCase {
    func testCRCCheckValue() {
        XCTAssertEqual(CRC16.checksum(Array("123456789".utf8)), 0x29B1)
    }

    func testCOBSRoundTripsEdgeSizes() {
        var rng = SystemRandomNumberGenerator()
        for size in [0, 1, 2, 253, 254, 255, 256, 508, 509, 4099] {
            for pattern in 0..<3 {
                let input: [UInt8] = (0..<size).map { i in
                    pattern == 0 ? 0 : pattern == 1 ? UInt8(1 + i % 255) : UInt8.random(in: 0...255, using: &rng)
                }
                let encoded = COBS.encode(input)
                XCTAssertFalse(encoded.contains(0))
                XCTAssertLessThanOrEqual(encoded.count, size + size / 254 + 1)
                XCTAssertEqual(COBS.decode(encoded), input, "size \(size) pattern \(pattern)")
            }
        }
        XCTAssertNil(COBS.decode([0x05, 1, 2]))
        XCTAssertNil(COBS.decode([0x02, 0]))
    }

    func testMaxEncodedMatchesFirmware() {
        // GP_MAX_ENCODED in glance_proto.h.
        XCTAssertEqual(Wire.maxEncoded, 4099 + (4099 + 253) / 254)
        let worst = Packet.unknown(type: 0x7F, payload: [UInt8](repeating: 0xAA, count: Wire.maxPayload)).encoded()
        XCTAssertEqual(worst.count, Wire.maxEncoded + 1)
    }

    func testEveryPacketRoundTrips() {
        var info = BoardInfo()
        info.firmwareVersion = (1, 2, 3)
        info.panel = 2
        info.touch = 1
        info.uid = [1, 2, 3, 4, 5, 6]
        info.flags = [.idle, .boot, .flipped]
        info.panelID = 0x858552
        info.uptimeMs = 123_456
        info.freeHeap = 200_000
        let packets: [Packet] = [
            .hello(version: 1),
            .draw(DrawCommand(x: 3, y: 4, w: 2, h: 1, encoding: .raw565, data: [0xF8, 0, 0, 0x1F])),
            .frameEnd(seq: 65535),
            .backlight(128),
            .led(r: 1, g: 2, b: 3),
            .time(unix: 1_796_646_480, tzMinutes: -300),
            .rotate(flipped: true),
            .touchCalibration(TouchCalibration(ax: 1, bx: -2, cx: 3, ay: -4, by: 5, cy: -6)),
            .config(key: 1, value: -1),
            .reboot,
            .bye,
            .info(info),
            .ack(seq: 7, errors: 2),
            .touch(phase: .move, x: 319, y: 239, rawX: 4000, rawY: 12),
            .button(id: 0, event: .longPress),
            .light(4095),
            .log(level: 1, text: "héllo"),
            .unknown(type: 0x70, payload: [0, 0, 1]),
        ]
        var stream = [UInt8]()
        for p in packets { p.encode(into: &stream) }
        var framer = PacketFramer()
        let got = framer.push(stream)
        XCTAssertEqual(got, packets.map { .packet($0) })
        XCTAssertEqual(info.payload.count, 34)
    }

    func testTrailingBytesAreIgnoredAndShortPayloadsAreErrors() {
        XCTAssertEqual(Packet.decode(type: MessageType.ack, payload: [1, 0, 0, 0, 9, 9]), .ack(seq: 1, errors: 0))
        XCTAssertNil(Packet.decode(type: MessageType.ack, payload: [1, 0, 0]))
        XCTAssertNil(Packet.decode(type: MessageType.info, payload: [1, 2, 3]))
    }

    func testFramerResyncsAfterGarbageCorruptionAndTruncation() {
        let a = Packet.frameEnd(seq: 1).encoded()
        let b = Packet.frameEnd(seq: 2).encoded()
        let c = Packet.frameEnd(seq: 3).encoded()
        var corrupted = b
        corrupted[2] ^= 0x40
        let truncated = Array(c.dropLast(3)) // no delimiter: merges into the next frame
        var stream: [UInt8] = [0x13, 0x37, 0xFF, 0x00] // boot noise
        stream += a + corrupted + truncated + [0] + c
        // An over-long run of non-zero bytes is dropped as one error.
        stream += [UInt8](repeating: 0x55, count: Wire.maxEncoded + 10) + [0] + a
        var framer = PacketFramer()
        let events = framer.push(stream)
        let packets = events.compactMap { if case .packet(let p) = $0 { return p } else { return nil } }
        XCTAssertEqual(packets, [.frameEnd(seq: 1), .frameEnd(seq: 3), .frameEnd(seq: 1)])
        XCTAssertEqual(framer.errors, 4)
        XCTAssertTrue(events.contains(.error(.badCRC)))
        XCTAssertTrue(events.contains(.error(.tooLong)))
    }

    func testFramerDeliversByteAtATime() {
        let p = Packet.draw(DrawCommand(x: 0, y: 0, w: 320, h: 6, encoding: .raw565, data: [UInt8](repeating: 0, count: 3840)))
        var framer = PacketFramer()
        var got: [PacketFramer.Event] = []
        for byte in p.encoded() { got += framer.push([byte]) }
        XCTAssertEqual(got, [.packet(p)])
    }

    func testBootLogTextIsReported() {
        var framer = PacketFramer()
        let events = framer.push(Array("glance: boot 0.1.0\r\nglance: panel ST7789\r\n".utf8) + [0] + Packet.light(5).encoded())
        XCTAssertTrue(events.contains(.text("glance: boot 0.1.0\r\nglance: panel ST7789")))
        XCTAssertEqual(events.last, .packet(.light(5)))
    }

    func testTouchCalibrationFit() {
        // Raw readings with swapped axes, mirrored x and an offset.
        let screen = [Point(20, 20), Point(300, 20), Point(300, 220), Point(20, 220), Point(160, 120)]
        let raw = screen.map { Point(200 + $0.y * 14, 3900 - $0.x * 11) }
        let cal = try! XCTUnwrap(TouchCalibration.fit(raw: raw, screen: screen))
        for (r, s) in zip(raw, screen) {
            let p = cal.apply(rawX: r.x, rawY: r.y)
            XCTAssertLessThanOrEqual(abs(p.x - s.x), 1)
            XCTAssertLessThanOrEqual(abs(p.y - s.y), 1)
        }
        XCTAssertNil(TouchCalibration.fit(raw: [Point(0, 0), Point(1, 1), Point(2, 2)], screen: screen.prefix(3).map { $0 }))
    }
}
