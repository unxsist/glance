import Foundation
import XCTest

@testable import GlanceProtocol

/// The wireless link's crypto and handshake, without sockets. The same
/// vectors run against the firmware's C (firmware/host/nettest.c), and both
/// are compared with OpenSSL by firmware/host/crosscheck.py.
final class WirelessCryptoTests: XCTestCase {
    private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    private func bytes(_ s: String) -> [UInt8] {
        stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }
    }

    func testSHA256() {
        XCTAssertEqual(hex(GlanceCrypto.SHA256.hash(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(hex(GlanceCrypto.SHA256.hash([UInt8]())), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(hex(GlanceCrypto.SHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testHMACAndHKDF() {
        XCTAssertEqual(hex(GlanceCrypto.HMACSHA256.mac(key: [UInt8](repeating: 0x0b, count: 20), Array("Hi There".utf8))),
                       "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
        XCTAssertEqual(hex(GlanceCrypto.HMACSHA256.mac(key: Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))),
                       "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        XCTAssertEqual(hex(GlanceCrypto.HMACSHA256.mac(key: [UInt8](repeating: 0xaa, count: 131),
                                                       Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8))),
                       "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
        let prk = GlanceCrypto.HKDF.extract(salt: Array(0..<13), ikm: [UInt8](repeating: 0x0b, count: 22))
        XCTAssertEqual(hex(prk), "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5")
        XCTAssertEqual(hex(GlanceCrypto.HKDF.expand(prk: prk, info: Array(0xf0...0xf9), count: 42)),
                       "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
    }

    func testChaChaPolyRFC8439() {
        let key = [UInt8](0..<32)
        XCTAssertEqual(hex(GlanceCrypto.ChaCha20.block(key: key, counter: 1, nonce: bytes("000000090000004a00000000"))),
                       "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4e"
                           + "d2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e")
        let sun = Array("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".utf8)
        var data = sun
        GlanceCrypto.ChaCha20.xor(key: key, counter: 1, nonce: bytes("000000000000004a00000000"), &data)
        XCTAssertEqual(hex(Array(data.prefix(16))), "6e2e359a2568f98041ba0728dd0d6981")
        XCTAssertEqual(hex(GlanceCrypto.Poly1305.mac(key: bytes("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b"),
                                                     Array("Cryptographic Forum Research Group".utf8))),
                       "a8061dc1305136c6c22b8baf0c0127a9")
        let akey = [UInt8](0x80..<0xa0)
        let nonce = bytes("070000004041424344454647"), aad = bytes("50515253c0c1c2c3c4c5c6c7")
        data = sun
        let tag = GlanceCrypto.ChaChaPoly.seal(key: akey, nonce: nonce, aad: aad, &data)
        XCTAssertEqual(hex(Array(data.prefix(16))), "d31a8d34648e60db7b86afbc53ef7ec2")
        XCTAssertEqual(hex(tag), "1ae10b594f09e26a7e902ecbd0600691")
        var flipped = data
        flipped[5] ^= 1
        let before = flipped
        XCTAssertFalse(GlanceCrypto.ChaChaPoly.open(key: akey, nonce: nonce, aad: aad, &flipped, tag: tag))
        XCTAssertEqual(flipped, before, "a refused record is not decrypted")
        XCTAssertTrue(GlanceCrypto.ChaChaPoly.open(key: akey, nonce: nonce, aad: aad, &data, tag: tag))
        XCTAssertEqual(data, sun)
    }
}

final class SecureChannelTests: XCTestCase {
    let key = [UInt8](repeating: 0x5a, count: 32)
    let uid: [UInt8] = [0x02, 0x11, 0x22, 0x33, 0x44, 0x55]

    /// Runs a handshake; returns the open pair.
    private func pair(boardKey: [UInt8]? = nil, hostKnows: [UInt8]?? = nil) -> (board: SecureChannel, host: SecureChannel) {
        let (b, hello1) = SecureChannel.board(key: boardKey ?? key, uid: uid)
        let known: [UInt8]? = hostKnows ?? key
        let h = SecureChannel.host { $0 == self.uid ? known : nil }
        let hello2 = h.push(hello1).send
        let finish = b.push(hello2).send
        _ = h.push(finish)
        return (b, h)
    }

    func testHandshakeOpensBothWaysAndCarriesBytes() {
        let (b, h) = pair()
        XCTAssertEqual(b.state, .open)
        XCTAssertEqual(h.state, .open)
        XCTAssertEqual(h.uid, uid)
        let r1 = h.push(b.seal(Array("touch".utf8)))
        XCTAssertEqual(r1.delivered, Array("touch".utf8))
        let big = (0..<10000).map { UInt8($0 & 0xff) }
        let sealed = h.seal(big)
        XCTAssertGreaterThan(sealed.count, big.count, "records add a length and a tag")
        // Byte by byte, as TCP may hand it over.
        var got: [UInt8] = []
        for byte in sealed { got += b.push([byte]).delivered }
        XCTAssertEqual(got, big)
    }

    func testWrongSecretFailsOnBothSides() {
        // The key id in HELLO1 already differs: the host says it does not
        // know this board (under that key) and never opens.
        let (b, h) = pair(boardKey: [UInt8](repeating: 0x11, count: 32))
        XCTAssertEqual(b.failure, .unknownBoard)
        XCTAssertNotEqual(h.state, .open)
    }

    func testUnknownBoardIsTold() {
        let (b, h) = pair(hostKnows: .some(nil))
        XCTAssertEqual(b.failure, .unknownBoard)
        XCTAssertEqual(h.failure, .unknownBoard)
    }

    func testReplayedReorderedAndDamagedRecordsCloseTheLink() {
        // Replay: the same record twice.
        var (b, h) = pair()
        let r = b.seal([1, 2, 3])
        XCTAssertEqual(h.push(r).delivered, [1, 2, 3])
        XCTAssertEqual(h.push(r).delivered, [])
        XCTAssertEqual(h.failure, .badRecord)

        // Reorder: the second record first.
        (b, h) = pair()
        let r1 = b.seal([1]), r2 = b.seal([2])
        XCTAssertEqual(h.push(r2).delivered, [])
        XCTAssertEqual(h.failure, .badRecord)
        _ = r1

        // A dropped record: the next one does not open.
        (b, h) = pair()
        _ = b.seal([1])
        XCTAssertEqual(h.push(b.seal([2])).delivered, [])
        XCTAssertEqual(h.failure, .badRecord)

        // A flipped bit anywhere.
        for i in 0..<(2 + 3 + 16) {
            (b, h) = pair()
            var damaged = b.seal([7, 8, 9])
            damaged[i] ^= 0x40
            XCTAssertEqual(h.push(damaged).delivered, [], "byte \(i)")
            // A damaged length only makes the record look longer: nothing
            // is delivered while it waits; any other byte fails the tag.
            if i >= 2 { XCTAssertEqual(h.failure, .badRecord, "byte \(i)") }
        }

        // A record from an earlier session (same key, other nonces).
        let (old, _) = pair()
        let fromOld = old.seal([42])
        (b, h) = pair()
        XCTAssertEqual(h.push(fromOld).delivered, [])
        XCTAssertEqual(h.failure, .badRecord)
    }

    func testReplayedHandshakeDoesNotOpen() {
        // An attacker records a whole board session and plays it to the host
        // again: the host's fresh nonce makes the old FINISH wrong.
        let (b, hello1) = SecureChannel.board(key: key, uid: uid)
        let h = SecureChannel.host { _ in self.key }
        let finish = b.push(h.push(hello1).send).send
        _ = h.push(finish)
        XCTAssertEqual(h.state, .open)
        let again = SecureChannel.host { _ in self.key }
        _ = again.push(hello1)
        _ = again.push(finish)
        XCTAssertEqual(again.failure, .authentication)
    }

    func testAnImpostorWithTheSameIDButNotTheKeyIsRefused() {
        // It knows the uid and even the key id (both visible on the network).
        let (impostor, hello1) = SecureChannel.board(key: [UInt8](repeating: 0x77, count: 32), uid: uid)
        var forged = hello1
        let realKeyID = WirelessWire.keyID(key)
        forged.replaceSubrange(12..<16, with: realKeyID)  // after magic, version, flags, uid
        let h = SecureChannel.host { _ in self.key }
        let hello2 = h.push(forged).send
        let finish = impostor.push(hello2).send
        XCTAssertEqual(impostor.failure, .authentication, "it cannot check the host's tag either")
        _ = h.push(finish + [UInt8](repeating: 0, count: 16))
        XCTAssertNotEqual(h.state, .open)
    }

    func testDiscoveryOffersAreBoundToKeyNonceAndBoard() {
        let nonce: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let offer = WirelessWire.offer(key: key, uid: uid, nonce: nonce, port: 47123)
        XCTAssertEqual(WirelessWire.checkOffer(offer, key: key, uid: uid, nonce: nonce), 47123)
        XCTAssertNil(WirelessWire.checkOffer(offer, key: [UInt8](repeating: 1, count: 32), uid: uid, nonce: nonce))
        XCTAssertNil(WirelessWire.checkOffer(offer, key: key, uid: [0, 0, 0, 0, 0, 1], nonce: nonce))
        XCTAssertNil(WirelessWire.checkOffer(offer, key: key, uid: uid, nonce: [8, 7, 6, 5, 4, 3, 2, 1]), "an old offer")
        for i in 0..<offer.count {
            var bad = offer
            bad[i] ^= 1
            XCTAssertNil(WirelessWire.checkOffer(bad, key: key, uid: uid, nonce: nonce), "byte \(i)")
        }
        let q = WirelessWire.Query(uid: uid, nonce: nonce, keyID: WirelessWire.keyID(key))
        XCTAssertEqual(WirelessWire.Query(q.bytes), q)
        XCTAssertNil(WirelessWire.Query(Array(q.bytes.dropLast())))
    }

    func testJoinAndStatusRoundTripAndNeverCarryThePasswordBack() throws {
        let join = WirelessJoin(ssid: "ExampleNet", password: "correct horse", key: key, port: 47478, hints: ["192.0.2.10"])
        let parsed = try XCTUnwrap(WirelessJoin(payload: try join.payload()))
        XCTAssertEqual(parsed, join)
        XCTAssertThrowsError(try WirelessJoin(ssid: "", password: "", key: key).validate())
        XCTAssertThrowsError(try WirelessJoin(ssid: "x", password: "short", key: key).validate())
        XCTAssertThrowsError(try WirelessJoin(ssid: "x", password: "", key: [UInt8](repeating: 0, count: 32)).validate())

        var st = WirelessStatus()
        st.state = .online
        st.configured = true
        st.rssi = -61
        st.address = "192.0.2.20"
        st.hostAddress = "192.0.2.10"
        st.hostPort = 47478
        st.keyID = WirelessWire.keyID(key)
        st.connects = 3
        st.drops = 1
        st.ssid = "ExampleNet"
        XCTAssertEqual(WirelessStatus(payload: st.payload), st)
        XCTAssertFalse(String(decoding: st.payload, as: UTF8.self).contains("horse"))
    }

    func testRandomBytesNeverOpenAChannel() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let h = SecureChannel.host { _ in self.key }
            let junk = (0..<Int.random(in: 0..<200, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            _ = h.push(junk)
            XCTAssertNotEqual(h.state, .open)
            let (b, _) = SecureChannel.board(key: key, uid: uid)
            _ = b.push(junk)
            XCTAssertNotEqual(b.state, .open)
        }
    }
}
