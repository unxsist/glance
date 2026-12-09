import Foundation
import XCTest

@testable import GlanceProtocol

// TEMPORARY: proves that the library-backed GlanceCrypto and SecureChannel
// speak exactly what Glance's own pure-Swift code (LegacyCrypto.swift, as of
// 0.7.0) spoke: the old code seals and the new opens, the new seals and the
// old opens, on random inputs and through whole links in both roles.
// Removed with LegacyCrypto.swift in the next commit; the golden transcript
// in WirelessCryptoTests keeps the bytes fixed from then on.

/// SplitMix64, so a failure can be replayed.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
    mutating func bytes(_ n: Int) -> [UInt8] { (0..<n).map { _ in UInt8.random(in: 0...255, using: &self) } }
    mutating func length(_ choices: [Int]) -> Int { choices.randomElement(using: &self)! }
}

/// Both generations of the channel behind one face.
private protocol LinkEnd: AnyObject {
    func feed(_ b: [UInt8]) -> (send: [UInt8], delivered: [UInt8])
    func sealBytes(_ p: [UInt8]) -> [UInt8]
    var isOpen: Bool { get }
}

extension SecureChannel: LinkEnd {
    fileprivate func feed(_ b: [UInt8]) -> (send: [UInt8], delivered: [UInt8]) {
        let o = push(b)
        return (o.send, o.delivered)
    }
    fileprivate func sealBytes(_ p: [UInt8]) -> [UInt8] { seal(p) }
    fileprivate var isOpen: Bool { state == .open }
}

extension LegacySecureChannel: LinkEnd {
    fileprivate func feed(_ b: [UInt8]) -> (send: [UInt8], delivered: [UInt8]) {
        let o = push(b)
        return (o.send, o.delivered)
    }
    fileprivate func sealBytes(_ p: [UInt8]) -> [UInt8] { seal(p) }
    fileprivate var isOpen: Bool { state == .open }
}

final class LegacyCrossTests: XCTestCase {
    private let messageLengths = [0, 1, 2, 15, 16, 17, 63, 64, 65, 127, 128, 129, 255, 256, 1000, 4095, 4096]

    func testHMACAndHKDFMatchTheOldCode() {
        var rng = SeededRandom(state: 1)
        for _ in 0..<2000 {
            let key = rng.bytes(rng.length([0, 1, 16, 32, 63, 64, 65, 131]))
            let msg = rng.bytes(rng.length(messageLengths))
            XCTAssertEqual(GlanceCrypto.hmacSHA256(key: key, msg), LegacyGlanceCrypto.HMACSHA256.mac(key: key, msg))
            let salt = rng.bytes(rng.length([0, 13, 32, 80])), ikm = rng.bytes(rng.length([1, 22, 32, 80]))
            let info = rng.bytes(rng.length([0, 10, 20, 80])), count = rng.length([1, 32, 42, 64, 96, 200])
            let old = LegacyGlanceCrypto.HKDF.expand(prk: LegacyGlanceCrypto.HKDF.extract(salt: salt, ikm: ikm), info: info, count: count)
            XCTAssertEqual(GlanceCrypto.hkdfSHA256(ikm: ikm, salt: salt, info: info, count: count), old)
        }
    }

    func testOldSealsNewOpensAndNewSealsOldOpens() {
        var rng = SeededRandom(state: 2)
        for round in 0..<2000 {
            let key = rng.bytes(32), nonce = rng.bytes(12)
            let aad = rng.bytes(rng.length([0, 2, 12, 17, 40]))
            let plain = rng.bytes(rng.length(messageLengths))

            // Old seals, new opens.
            var oldCipher = plain
            let oldTag = LegacyGlanceCrypto.ChaChaPoly.seal(key: key, nonce: nonce, aad: aad, &oldCipher)
            XCTAssertEqual(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: oldCipher, tag: oldTag), plain, "round \(round)")

            // New seals (the same bytes), old opens.
            let new = GlanceCrypto.seal(key: key, nonce: nonce, aad: aad, plain)
            XCTAssertEqual(new.ciphertext, oldCipher)
            XCTAssertEqual(new.tag, oldTag)
            var opened = new.ciphertext
            XCTAssertTrue(LegacyGlanceCrypto.ChaChaPoly.open(key: key, nonce: nonce, aad: aad, &opened, tag: new.tag))
            XCTAssertEqual(opened, plain)

            // Damage refused by both.
            var tag = new.tag
            tag[Int.random(in: 0..<16, using: &rng)] ^= 1 << UInt8.random(in: 0..<8, using: &rng)
            var c = new.ciphertext
            XCTAssertNil(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: c, tag: tag))
            XCTAssertFalse(LegacyGlanceCrypto.ChaChaPoly.open(key: key, nonce: nonce, aad: aad, &c, tag: tag))
            if !plain.isEmpty {
                var damaged = new.ciphertext
                damaged[Int.random(in: 0..<damaged.count, using: &rng)] ^= 0x01
                XCTAssertNil(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: damaged, tag: new.tag))
                XCTAssertFalse(LegacyGlanceCrypto.ChaChaPoly.open(key: key, nonce: nonce, aad: aad, &damaged, tag: new.tag))
            }
        }
    }

    func testDiscoveryMatchesTheOldCode() {
        var rng = SeededRandom(state: 3)
        for _ in 0..<500 {
            let key = rng.bytes(32), uid = rng.bytes(6), nonce = rng.bytes(8)
            let port = UInt16.random(in: 1...65535, using: &rng)
            XCTAssertEqual(WirelessWire.keyID(key), LegacyWirelessWire.keyID(key))
            let offer = WirelessWire.offer(key: key, uid: uid, nonce: nonce, port: port)
            XCTAssertEqual(offer, LegacyWirelessWire.offer(key: key, uid: uid, nonce: nonce, port: port))
            XCTAssertEqual(LegacyWirelessWire.checkOffer(offer, key: key, uid: uid, nonce: nonce), port)
            XCTAssertEqual(WirelessWire.checkOffer(LegacyWirelessWire.offer(key: key, uid: uid, nonce: nonce, port: port),
                                                   key: key, uid: uid, nonce: nonce), port)
        }
    }

    /// Handshake, then records both ways, fed in random pieces as TCP may.
    private func talk(board: LinkEnd, hello1: [UInt8], host: LinkEnd, rng: inout SeededRandom, file: StaticString = #filePath, line: UInt = #line) {
        let hello2 = host.feed(hello1).send
        let finish = board.feed(hello2).send
        XCTAssertEqual(host.feed(finish).send, [], file: file, line: line)
        XCTAssertTrue(board.isOpen && host.isOpen, "handshake", file: file, line: line)
        func pieces(_ wire: [UInt8], into end: LinkEnd, rng: inout SeededRandom) -> [UInt8] {
            var got: [UInt8] = [], at = 0
            while at < wire.count {
                let n = min(wire.count - at, Int.random(in: 1...700, using: &rng))
                got += end.feed(Array(wire[at..<(at + n)])).delivered
                at += n
            }
            return got
        }
        for size in [1, 27, 300, 4096, 4097, 10000] {
            let down = rng.bytes(size), up = rng.bytes(size)
            XCTAssertEqual(pieces(host.sealBytes(down), into: board, rng: &rng), down, "host to board, \(size)", file: file, line: line)
            XCTAssertEqual(pieces(board.sealBytes(up), into: host, rng: &rng), up, "board to host, \(size)", file: file, line: line)
        }
    }

    func testOldBoardTalksToNewHostAndNewBoardToOldHost() {
        var rng = SeededRandom(state: 4)
        for _ in 0..<50 {
            let key = rng.bytes(32), uid = rng.bytes(6)
            let (oldBoard, oldHello1) = LegacySecureChannel.board(key: key, uid: uid, nonce: rng.bytes(16))
            talk(board: oldBoard, hello1: oldHello1, host: SecureChannel.host(nonce: rng.bytes(16)) { $0 == uid ? key : nil }, rng: &rng)
            let (newBoard, newHello1) = SecureChannel.board(key: key, uid: uid, nonce: rng.bytes(16))
            talk(board: newBoard, hello1: newHello1, host: LegacySecureChannel.host(nonce: rng.bytes(16)) { $0 == uid ? key : nil }, rng: &rng)
        }
    }

    /// The golden transcript in WirelessCryptoTests came from the firmware's
    /// old C; the old Swift makes the same bytes.
    func testTheOldSwiftMakesTheGoldenTranscript() {
        let key = (0..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 1) }
        let uid: [UInt8] = [0x02, 0xc0, 0xff, 0xee, 0x00, 0xa1]
        let nb = (0..<16).map { UInt8(0x10 + $0) }, nh = (0..<16).map { UInt8(0x20 + $0) }
        func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex(LegacyWirelessWire.offer(key: key, uid: uid, nonce: Array(1...8), port: 47478)),
                       "474c4e43010202c0ffee00a1010203040506070876b97ee0adc5342e82a8e152d627f31a9167")
        let (board, hello1) = LegacySecureChannel.board(key: key, uid: uid, nonce: nb)
        let host = LegacySecureChannel.host(nonce: nh) { $0 == uid ? key : nil }
        let hello2 = host.push(hello1).send
        XCTAssertEqual(hex(hello2), "474c4e4b0100202122232425262728292a2b2c2d2e2f30fc0d25b8d5b863c8ff40680a8854b3")
        let finish = board.push(hello2).send
        XCTAssertEqual(hex(finish), "a9f88b4107ecc09be21bc7a69f0ac8bf")
        host.push(finish)
        XCTAssertEqual(hex(host.seal(Array("glance golden host record 1".utf8))),
                       "1b00fabcceaa5019a43495d84ec95548fd12fd60611d0b19e84d0f196d74ff1117ad4feff3485169149d8a73d2")
        XCTAssertEqual(hex(host.seal((0..<300).map { UInt8(truncatingIfNeeded: $0 * 13) })), WirelessCryptoTests.goldenH2B1)
        XCTAssertEqual(hex(board.seal(Array("tap 160,120".utf8))), "0b00c8ac468c2b92174a54a5b2ebc0412fac7c18885d584bd83d9a20e1")
    }
}
