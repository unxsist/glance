import Foundation
import XCTest

@testable import GlanceProtocol

/// The wireless link's crypto, as the system's library computes it here:
/// RFC vectors, then the whole link against a transcript that the firmware's
/// C made (firmware/host/nettest.c holds the same bytes). The firmware and
/// this layer are also compared with OpenSSL and Python on random inputs by
/// firmware/host/crosscheck.py.
final class WirelessCryptoTests: XCTestCase {
    private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    private func bytes(_ s: String) -> [UInt8] {
        stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }
    }

    func testTheLibraryIsThereAndPassesItsCheck() {
        XCTAssertNil(GlanceCrypto.unavailableReason)
        XCTAssertFalse(GlanceCrypto.backend.isEmpty)
    }

    func testHMACRFC4231() {
        XCTAssertEqual(hex(GlanceCrypto.hmacSHA256(key: [UInt8](repeating: 0x0b, count: 20), Array("Hi There".utf8))),
                       "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
        XCTAssertEqual(hex(GlanceCrypto.hmacSHA256(key: Array("Jefe".utf8), Array("what do ya want for nothing?".utf8))),
                       "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        XCTAssertEqual(hex(GlanceCrypto.hmacSHA256(key: [UInt8](repeating: 0xaa, count: 131),
                                                   Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8))),
                       "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
        // An empty key is 64 zero bytes (RFC 2104); every backend agrees.
        XCTAssertEqual(GlanceCrypto.hmacSHA256(key: [], Array("x".utf8)),
                       GlanceCrypto.hmacSHA256(key: [UInt8](repeating: 0, count: 64), Array("x".utf8)))
    }

    func testHKDFRFC5869() {
        XCTAssertEqual(hex(GlanceCrypto.hkdfSHA256(ikm: [UInt8](repeating: 0x0b, count: 22), salt: Array(0..<13), info: Array(0xf0...0xf9), count: 42)),
                       "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
        // Test case 3: no salt, no info.
        XCTAssertEqual(hex(GlanceCrypto.hkdfSHA256(ikm: [UInt8](repeating: 0x0b, count: 22), salt: [], info: [], count: 42)),
                       "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8")
    }

    func testChaChaPolyRFC8439() {
        let sun = Array("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".utf8)
        let key = [UInt8](0x80..<0xa0)
        let nonce = bytes("070000004041424344454647"), aad = bytes("50515253c0c1c2c3c4c5c6c7")
        let sealed = GlanceCrypto.seal(key: key, nonce: nonce, aad: aad, sun)
        XCTAssertEqual(hex(sealed.ciphertext),
                       "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b"
                           + "1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc"
                           + "3ff4def08e4b7a9de576d26586cec64b6116")
        XCTAssertEqual(hex(sealed.tag), "1ae10b594f09e26a7e902ecbd0600691")
        XCTAssertEqual(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: sealed.ciphertext, tag: sealed.tag), sun)
        var flipped = sealed.ciphertext
        flipped[5] ^= 1
        XCTAssertNil(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: flipped, tag: sealed.tag))
        var badTag = sealed.tag
        badTag[15] ^= 0x80
        XCTAssertNil(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: sealed.ciphertext, tag: badTag))
        XCTAssertNil(GlanceCrypto.open(key: key, nonce: nonce, aad: [], ciphertext: sealed.ciphertext, tag: sealed.tag))
        XCTAssertNil(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: sealed.ciphertext, tag: Array(sealed.tag.prefix(15))))
        // Nothing to encrypt still has a tag over the associated data.
        let empty = GlanceCrypto.seal(key: key, nonce: nonce, aad: aad, [])
        XCTAssertEqual(empty.ciphertext, [])
        XCTAssertEqual(GlanceCrypto.open(key: key, nonce: nonce, aad: aad, ciphertext: [], tag: empty.tag), [])
    }

    func testConstantTimeEqualAndRandom() {
        XCTAssertTrue(GlanceCrypto.constantTimeEqual([], []))
        XCTAssertTrue(GlanceCrypto.constantTimeEqual([1, 2, 3], [1, 2, 3]))
        XCTAssertFalse(GlanceCrypto.constantTimeEqual([1, 2, 3], [1, 2, 4]))
        XCTAssertFalse(GlanceCrypto.constantTimeEqual([1, 2, 3], [1, 2]))
        XCTAssertEqual(GlanceCrypto.secureRandomBytes(0).count, 0)
        XCTAssertEqual(GlanceCrypto.secureRandomBytes(13).count, 13)
        XCTAssertNotEqual(GlanceCrypto.secureRandomBytes(16), GlanceCrypto.secureRandomBytes(16))
    }

    /// The link's bytes for fixed inputs, as Glance 0.7.0's own crypto and
    /// the firmware's (then hand-written) C produced them. Any change here is
    /// a change of the wire format; the firmware's nettest checks the same.
    func testGoldenTranscriptFromTheFirmware() {
        let key = (0..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 1) }
        let uid: [UInt8] = [0x02, 0xc0, 0xff, 0xee, 0x00, 0xa1]
        let qn: [UInt8] = Array(1...8)
        let nb = (0..<16).map { UInt8(0x10 + $0) }, nh = (0..<16).map { UInt8(0x20 + $0) }
        XCTAssertEqual(hex(WirelessWire.keyID(key)), "f7a55cc1")
        XCTAssertEqual(hex(WirelessWire.Query(uid: uid, nonce: qn, keyID: WirelessWire.keyID(key)).bytes),
                       "474c4e43010102c0ffee00a10102030405060708f7a55cc1")
        let offer = WirelessWire.offer(key: key, uid: uid, nonce: qn, port: 47478)
        XCTAssertEqual(hex(offer), "474c4e43010202c0ffee00a1010203040506070876b97ee0adc5342e82a8e152d627f31a9167")
        XCTAssertEqual(WirelessWire.checkOffer(offer, key: key, uid: uid, nonce: qn), 47478)

        let (board, hello1) = SecureChannel.board(key: key, uid: uid, nonce: nb)
        XCTAssertEqual(hex(hello1), "474c4e4b010002c0ffee00a1f7a55cc1101112131415161718191a1b1c1d1e1f")
        let host = SecureChannel.host(nonce: nh) { $0 == uid ? key : nil }
        let hello2 = host.push(hello1).send
        XCTAssertEqual(hex(hello2), "474c4e4b0100202122232425262728292a2b2c2d2e2f30fc0d25b8d5b863c8ff40680a8854b3")
        let finish = board.push(hello2).send
        XCTAssertEqual(hex(finish), "a9f88b4107ecc09be21bc7a69f0ac8bf")
        XCTAssertEqual(host.push(finish).send, [])
        XCTAssertEqual(board.state, .open)
        XCTAssertEqual(host.state, .open)

        let h1 = Array("glance golden host record 1".utf8)
        let h2 = (0..<300).map { UInt8(truncatingIfNeeded: $0 * 13) }
        let r0 = host.seal(h1), r1 = host.seal(h2)
        XCTAssertEqual(hex(r0), "1b00fabcceaa5019a43495d84ec95548fd12fd60611d0b19e84d0f196d74ff1117ad4feff3485169149d8a73d2")
        XCTAssertEqual(hex(r1), WirelessCryptoTests.goldenH2B1)
        XCTAssertEqual(board.push(r0 + r1).delivered, h1 + h2)
        let b0 = board.seal(Array("tap 160,120".utf8)), b1 = board.seal(Array("board record 2".utf8))
        XCTAssertEqual(hex(b0), "0b00c8ac468c2b92174a54a5b2ebc0412fac7c18885d584bd83d9a20e1")
        XCTAssertEqual(hex(b1), "0e0083db80a972f1b990b2e8e5364f15990c1626bd9afe79049c5d7c85c6eb20")
        XCTAssertEqual(host.push(b0 + b1).delivered, Array("tap 160,120board record 2".utf8))
    }

    /// The 300-byte record.
    static let goldenH2B1 = "2c014d05994ce053665e334e3d5e4d2ec5d00870e4b3939dccd1fb1b05c6d2c019a6242d65605fd9ed9eb39e8d869ad5"
        + "7e320ae7ccf8400bb050ac28c7e77e38248b467c659fb5d59751743d112e2a74e5e7385e694cc19a4a9b0519a6c41585"
        + "9a9974037e6ab12a9168409b15e790cdcd9c5af3df1560cc7b5dbf4dc348387366e4adbd706be031ac86a2c1714bf203"
        + "b056a81d9c0b94112ce9c368059f84d5da5dcd261ec12f73b619fda7db1ae649c8771a7826a3571558d027b43d9754d9"
        + "98b39d746a64f9b75c8a1d72ef5b7c27164379c47861d3a014951e9d8658045fdab8017bee30ca6cbacfaf4e69561028"
        + "606b6f460a6febf65273279c45deba48d4a2cb7ff3d64ae4f9e412b5aad803892a98e92e30cb4ae153a541221d364b0d"
        + "3cab3f26a5ab14c1c1925c89f7dcb34850adcdb2fb651d786620e9499464"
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

    func testABoardOfAnotherVersionLearnsTheHostsVersion() {
        // A future board (version 2): the host reads the first six bytes,
        // answers with its own version and status 3, and stops.
        let (_, hello1) = SecureChannel.board(key: key, uid: uid)
        var future = hello1
        future[4] = 2
        let h = SecureChannel.host { _ in self.key }
        let reply = h.push(Array(future.prefix(6))).send
        XCTAssertEqual(h.failure, .versionMismatch(2))
        XCTAssertEqual(h.peerVersion, 2)
        XCTAssertEqual(reply, Array("GLNK".utf8) + [WirelessWire.version, WirelessWire.statusVersion] + [UInt8](repeating: 0, count: 32))
        XCTAssertEqual(h.push(Array(future.dropFirst(6))).send, [], "nothing more after the failure")

        // This board against a host of version 2: it learns from the first
        // six bytes of the answer, whatever follows.
        let (b, _) = SecureChannel.board(key: key, uid: uid)
        b.push(Array("GLNK".utf8) + [2, WirelessWire.statusVersion])
        XCTAssertEqual(b.failure, .versionMismatch(2))
        XCTAssertEqual(b.peerVersion, 2)

        // And the answer a version 1 host sends to a future board.
        let (b1, _) = SecureChannel.board(key: key, uid: uid)
        b1.push(reply)
        XCTAssertEqual(b1.failure, .versionMismatch(1))
        XCTAssertEqual(WirelessBoard.errorCode(b1.failure!), 7)
    }

    func testTheVersionIsReadBeforeTheRestAndNeverFallsBack() {
        // A host of version 1 refuses an old board (version 0) too: no
        // fallback to an older link.
        let (_, hello1) = SecureChannel.board(key: key, uid: uid)
        var old = hello1
        old[4] = 0
        let h = SecureChannel.host { _ in self.key }
        XCTAssertEqual(h.push(old).send.count, WirelessWire.hello2Size)
        XCTAssertEqual(h.failure, .versionMismatch(0))
        // Not Glance at all: refused after the magic, without an answer.
        let h2 = SecureChannel.host { _ in self.key }
        XCTAssertEqual(h2.push(Array("GET / HTTP/1.1\r\n".utf8)).send, [])
        XCTAssertEqual(h2.failure, .protocolError)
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
