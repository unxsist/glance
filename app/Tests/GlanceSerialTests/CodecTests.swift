import Foundation
import XCTest

@testable import GlanceSerial

final class SLIPTests: XCTestCase {
    func testEncodeEscapesDelimiterAndEscape() {
        XCTAssertEqual(SLIP.encode(Data([0x01, 0xC0, 0x02, 0xDB, 0x03])),
                       Data([0xC0, 0x01, 0xDB, 0xDC, 0x02, 0xDB, 0xDD, 0x03, 0xC0]))
        XCTAssertEqual(SLIP.encode(Data()), Data([0xC0, 0xC0]))
    }

    func testRoundTripAcrossArbitrarySplits() {
        let packets = [Data([0xC0, 0xDB, 0xDC, 0xDD]), Data((0...255).map { UInt8($0) }), Data([0x42])]
        let stream = packets.map(SLIP.encode).reduce(Data(), +)
        for split in [1, 2, 3, 7, 64, stream.count] {
            var decoder = SLIPDecoder()
            var got: [Data] = []
            for start in stride(from: 0, to: stream.count, by: split) {
                for case let .packet(p) in decoder.feed(stream[start..<min(start + split, stream.count)]) { got.append(p) }
            }
            XCTAssertEqual(got, packets, "split \(split)")
        }
    }

    func testNoiseBetweenPacketsIsSetAsideNotFatal() {
        var decoder = SLIPDecoder()
        let boot = Data("ets Jun  8 2016\r\nboot:0x3 (DOWNLOAD_BOOT)\r\nwaiting for download\r\n".utf8)
        let events = decoder.feed(boot + SLIP.encode(Data([1, 2, 3])))
        XCTAssertEqual(events, [.packet(Data([1, 2, 3]))])
        XCTAssertTrue(String(decoding: decoder.noise, as: UTF8.self).contains("waiting for download"))
    }

    func testBadEscapeDropsOnePacketAndRecovers() {
        var decoder = SLIPDecoder()
        let events = decoder.feed(Data([0xC0, 0x01, 0xDB, 0x05, 0x02, 0xC0]) + SLIP.encode(Data([9])))
        XCTAssertEqual(events, [.badEscape, .packet(Data([9]))])
    }

    func testLostEndByteCostsAtMostTwoPackets() {
        var encoded = [SLIP.encode(Data([1, 1])), SLIP.encode(Data([2, 2])), SLIP.encode(Data([3, 3])), SLIP.encode(Data([4, 4]))]
        encoded[0].removeLast()   // the first packet's closing 0xC0 is lost
        var decoder = SLIPDecoder()
        let packets = decoder.feed(encoded.reduce(Data(), +)).compactMap { e -> Data? in
            if case let .packet(p) = e { return p }
            return nil
        }
        XCTAssertEqual(packets.last, Data([4, 4]))
        XCTAssertTrue(packets.contains(Data([3, 3])))
    }
}

final class ESPProtocolTests: XCTestCase {
    func testChecksumIsXorSeededWithEF() {
        XCTAssertEqual(ESPROM.checksum(Data()), 0xEF)
        XCTAssertEqual(ESPROM.checksum(Data([0xEF])), 0)
        XCTAssertEqual(ESPROM.checksum(Data([0x01, 0x02, 0x04])), 0xEF ^ 0x07)
    }

    func testRequestLayout() {
        // The SYNC frame esptool sends, byte for byte (header from its
        // struct.pack("<BBHI", 0, op, len, chk)).
        let request = ESPRequest(.sync, data: ESPROM.syncPayload)
        let expected = Data([0x00, 0x08, 0x24, 0x00, 0, 0, 0, 0, 0x07, 0x07, 0x12, 0x20]) + Data(repeating: 0x55, count: 32)
        XCTAssertEqual(request.encoded(), expected)
        XCTAssertEqual(ESPRequest.decode(expected), request)
        XCTAssertNil(ESPRequest.decode(expected.dropLast()), "size field must match")
    }

    func testDataPayloadHeader() {
        let payload = ESPROM.dataPayload(Data([0xAA, 0xBB]), sequence: 5)
        XCTAssertEqual(payload, Data([2, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xAA, 0xBB]))
    }

    func testResponseDecoding() {
        let raw = Data([0x01, 0x0A, 0x04, 0x00, 0x83, 0x1D, 0xF0, 0x00, 0, 0, 0, 0])
        let response = ESPResponse.decode(raw)
        XCTAssertEqual(response?.opcode, 0x0A)
        XCTAssertEqual(response?.value, 0x00F0_1D83)
        XCTAssertNil(ESPResponse.decode(Data([0x00] + raw.dropFirst())), "a request is not a response")
    }

    func testChipDecodingMatchesEsptoolsFormulas() {
        XCTAssertEqual(ESP32Chip.describe(word3: 0xA200, word5: 0x0110_0000, apbCtlDate: 0x8000_0000), "ESP32-D0WD-V3 (revision v3.1)")
        XCTAssertEqual(ESP32Chip.describe(word3: 0x0200, word5: 0, apbCtlDate: 0), "ESP32-D0WD (revision v0.0)")
        XCTAssertEqual(ESP32Chip.spiPadConfig(word3: 0, word5: 0), 0)
        // PICO-style custom pins: CLK 6, Q 17, D 8, CS 16, HD 11.
        let word5 = UInt32(6 | 17 << 5 | 8 << 10 | 16 << 15)
        XCTAssertEqual(ESP32Chip.spiPadConfig(word3: 11 << 4, word5: word5), 11 << 24 | 16 << 18 | 8 << 12 | 17 << 6 | 6)
    }

    func testESP32BaudRateScalingFollowsEsptool() {
        // Values from esptool ESP32ROM.change_baud: 790 * 15625 * 128 / 40 = 39.5 MHz believed.
        XCTAssertEqual(ESP32Chip.romBaudRate(for: 921_600, calibration: 790 << 7, efuseWord4: 0x80), 910_080)
        // A 26 MHz board whose ROM believes 26.4 MHz.
        let cali = UInt32(26_400_000.0 * 40 / (15625 * 100))
        XCTAssertEqual(ESP32Chip.romBaudRate(for: 460_800, calibration: cali << 7, efuseWord4: 100),
                       Int((460_800 * Double(cali) * 15625 * 100 / 40 / 26_000_000).rounded(.down)))
        XCTAssertEqual(ESP32Chip.romBaudRate(for: 921_600, calibration: 0, efuseWord4: 0), 921_600, "unreadable: unscaled")
    }

    func testBootModeHints() {
        XCTAssertNil(ESP32Flasher.bootModeHint("garbage"))
        XCTAssertNotNil(ESP32Flasher.bootModeHint("rst:0x1 (POWERON_RESET),boot:0x13 (SPI_FAST_FLASH_BOOT)")?.range(of: "boot:0x13"))
        XCTAssertNotNil(ESP32Flasher.bootModeHint("boot:0x3 (DOWNLOAD_BOOT)\r\nwaiting for download")?.range(of: "download mode"))
    }
}

final class MD5Tests: XCTestCase {
    func testRFC1321Vectors() {
        XCTAssertEqual(MD5.hex(Data()), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(MD5.hex(Data("abc".utf8)), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(MD5.hex(Data("message digest".utf8)), "f96b697d7cb7938d525a2f31aaf161d0")
        XCTAssertEqual(MD5.hex(Data("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8)),
                       "57edf4a22be3c955ac49da2e2107b67a")
    }

    func testIncrementalEqualsOneShot() {
        let data = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 * 7) })
        var md5 = MD5()
        for start in stride(from: 0, to: data.count, by: 61) { md5.update(data[start..<min(start + 61, data.count)]) }
        XCTAssertEqual(md5.finalize().map { String(format: "%02x", $0) }.joined(), MD5.hex(data))
    }
}

final class DeflateTests: XCTestCase {
    static func firmwareLike(_ count: Int, seed: UInt32 = 1) -> Data {
        // Code-like: repeated instruction patterns, tables, strings and padding.
        var out = [UInt8]()
        var x = seed
        let words = ["esp_timer", "lv_obj_create", "glance", "ILI9341", "touch", "0123456789abcdef"]
        while out.count < count {
            x = x &* 1_664_525 &+ 1_013_904_223
            switch x >> 29 {
            case 0, 1: out += Array(words[Int(x >> 8) % words.count].utf8)
            case 2: out += [UInt8](repeating: 0xFF, count: Int(x >> 20) % 300)
            case 3: out += [0x36, 0x41, 0x00, UInt8(truncatingIfNeeded: x >> 12), 0x0C, 0x02]
            default: out += (0..<8).map { UInt8(truncatingIfNeeded: x >> $0) }
            }
        }
        return Data(out.prefix(count))
    }

    func testRoundTripsThroughAStrictInflater() throws {
        var random = [UInt8](repeating: 0, count: 70_000)
        var x: UInt32 = 99
        for i in random.indices { x = x &* 1_103_515_245 &+ 12345; random[i] = UInt8(truncatingIfNeeded: x >> 16) }
        let cases: [(String, Data)] = [
            ("empty", Data()),
            ("one byte", Data([0x42])),
            ("random", Data(random)),
            ("erased flash", Data(repeating: 0xFF, count: 300_000)),
            ("firmware-like", Self.firmwareLike(400_000)),
            ("short repeats", Data((0..<5000).map { UInt8($0 % 3) })),
        ]
        for (name, data) in cases {
            let out = Deflate.zlib(data)
            XCTAssertEqual(try Inflate.zlib(out.data), [UInt8](data), name)
            XCTAssertEqual(out.uncompressedCount(afterCompressedBytes: out.data.count), data.count, name)
        }
    }

    func testCompressesFirmwareReasonably() {
        let data = Self.firmwareLike(400_000)
        let out = Deflate.zlib(data)
        XCTAssertLessThan(Double(out.data.count) / Double(data.count), 0.6)
        XCTAssertLessThan(Deflate.zlib(Data(repeating: 0xFF, count: 1 << 20)).data.count, 4096)
    }

    func testCheckpointsAreMonotonicAndConservative() throws {
        let data = Self.firmwareLike(200_000)
        let out = Deflate.zlib(data)
        var last = 0
        for prefix in stride(from: 0, through: out.data.count, by: 1024) {
            let n = out.uncompressedCount(afterCompressedBytes: prefix)
            XCTAssertGreaterThanOrEqual(n, last)
            last = n
        }
        // Never claims more than a decoder could have produced from the prefix.
        let half = out.data.count / 2
        let claimed = out.uncompressedCount(afterCompressedBytes: half)
        XCTAssertGreaterThan(claimed, 0)
        XCTAssertLessThan(claimed, data.count)
    }

    /// Cross-check with the reference zlib through Python, when present: zlib
    /// must accept our stream, and our test inflater must accept zlib's.
    func testAgreesWithReferenceZlib() throws {
        guard let python = ["/usr/bin/python3", "/usr/local/bin/python3", "/opt/homebrew/bin/python3"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw XCTSkip("no python3") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-deflate-\(getpid())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = Self.firmwareLike(150_000, seed: 7)
        try data.write(to: dir.appendingPathComponent("raw"))
        try Deflate.zlib(data).data.write(to: dir.appendingPathComponent("ours.z"))

        let script = """
        import sys, zlib
        d = sys.argv[1]
        raw = open(d + '/raw', 'rb').read()
        assert zlib.decompress(open(d + '/ours.z', 'rb').read()) == raw, 'zlib rejects or misreads our stream'
        open(d + '/theirs.z', 'wb').write(zlib.compress(raw, 9))
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-I", "-c", script, dir.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let theirs = try Data(contentsOf: dir.appendingPathComponent("theirs.z"))
        XCTAssertEqual(try Inflate.zlib(theirs), [UInt8](data))
    }
}
