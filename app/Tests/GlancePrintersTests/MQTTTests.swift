import Foundation
import XCTest

@testable import GlancePrinters

/// The MQTT bytes, against the examples and tables of the specification
/// (MQTT Version 3.1.1, OASIS Standard): no broker involved.
final class MQTTCodecTests: XCTestCase {
    func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    func testRemainingLengthAtEveryBoundaryOfTable2_4() {
        XCTAssertEqual(MQTTCodec.remainingLength(0), [0x00])
        XCTAssertEqual(MQTTCodec.remainingLength(127), [0x7F])
        XCTAssertEqual(MQTTCodec.remainingLength(128), [0x80, 0x01])
        XCTAssertEqual(MQTTCodec.remainingLength(16383), [0xFF, 0x7F])
        XCTAssertEqual(MQTTCodec.remainingLength(16384), [0x80, 0x80, 0x01])
        XCTAssertEqual(MQTTCodec.remainingLength(2_097_151), [0xFF, 0xFF, 0x7F])
        XCTAssertEqual(MQTTCodec.remainingLength(2_097_152), [0x80, 0x80, 0x80, 0x01])
        XCTAssertEqual(MQTTCodec.remainingLength(268_435_455), [0xFF, 0xFF, 0xFF, 0x7F])
        // The specification's own example: 321 is 0xC1 0x02.
        XCTAssertEqual(MQTTCodec.remainingLength(321), [0xC1, 0x02])
    }

    func testConnectWithUserAndPassword() {
        let packet = MQTTPacket.connect(.init(clientID: "glance", username: "bblp", password: "12345678", keepAlive: 30))
        let expected: [UInt8] = [0x10, 34]
            + [0x00, 0x04] + bytes("MQTT")  // protocol name (figure 3.2)
            + [0x04]  // protocol level 4 is version 3.1.1
            + [0xC2]  // user name, password, clean session
            + [0x00, 0x1E]  // keep alive: 30 s
            + [0x00, 0x06] + bytes("glance")
            + [0x00, 0x04] + bytes("bblp")
            + [0x00, 0x08] + bytes("12345678")
        XCTAssertEqual(packet.encoded(), expected)
    }

    func testConnectWithoutCredentialsSetsNoFlagsForThem() {
        let packet = MQTTPacket.connect(.init(clientID: "a", keepAlive: 10, cleanSession: false))
        XCTAssertEqual(packet.encoded(), [0x10, 13, 0x00, 0x04] + bytes("MQTT") + [0x04, 0x00, 0x00, 0x0A, 0x00, 0x01] + bytes("a"))
    }

    func testSubscribeHasTheReservedFlagBits() {
        // Figure 3.22 and 3.23: fixed header 0x82, packet id, topic filter, requested QoS.
        let packet = MQTTPacket.subscribe(packetID: 10, topics: [.init("a/b", qos: 1), .init("c/d", qos: 2)])
        XCTAssertEqual(packet.encoded(), [0x82, 14, 0x00, 0x0A, 0x00, 0x03] + bytes("a/b") + [0x01, 0x00, 0x03] + bytes("c/d") + [0x02])
    }

    func testPublish() {
        XCTAssertEqual(
            MQTTPacket.publish(.init(topic: "a/b", payload: bytes("hi"))).encoded(),
            [0x30, 7, 0x00, 0x03] + bytes("a/b") + bytes("hi"))
        // Figure 3.11: topic a/b with packet identifier 10, at quality 1.
        XCTAssertEqual(
            MQTTPacket.publish(.init(topic: "a/b", payload: [], qos: 1, packetID: 10)).encoded(),
            [0x32, 7, 0x00, 0x03] + bytes("a/b") + [0x00, 0x0A])
        XCTAssertEqual(MQTTPacket.publish(.init(topic: "t", payload: [1], qos: 1, retain: true, duplicate: true, packetID: 2)).encoded().first, 0x3B)
    }

    func testTheSmallPackets() {
        XCTAssertEqual(MQTTPacket.pingreq.encoded(), [0xC0, 0x00])
        XCTAssertEqual(MQTTPacket.pingresp.encoded(), [0xD0, 0x00])
        XCTAssertEqual(MQTTPacket.disconnect.encoded(), [0xE0, 0x00])
        XCTAssertEqual(MQTTPacket.connack(sessionPresent: false, code: 0).encoded(), [0x20, 0x02, 0x00, 0x00])
        XCTAssertEqual(MQTTPacket.connack(sessionPresent: true, code: 5).encoded(), [0x20, 0x02, 0x01, 0x05])
        XCTAssertEqual(MQTTPacket.suback(packetID: 1, codes: [0, 0x80]).encoded(), [0x90, 0x04, 0x00, 0x01, 0x00, 0x80])
        XCTAssertEqual(MQTTPacket.puback(packetID: 258).encoded(), [0x40, 0x02, 0x01, 0x02])
    }

    func testEveryPacketSurvivesTheRoundTrip() throws {
        let packets: [MQTTPacket] = [
            .connect(.init(clientID: "glance-1", username: "bblp", password: "12345678", keepAlive: 30)),
            .connect(.init(clientID: "x", keepAlive: 0, cleanSession: false)),
            .connack(sessionPresent: false, code: 0), .connack(sessionPresent: true, code: 4),
            .publish(.init(topic: "device/01S00A000000000/report", payload: bytes(#"{"print":{}}"#))),
            .publish(.init(topic: "t", payload: [], qos: 1, retain: true, duplicate: true, packetID: 77)),
            .puback(packetID: 77),
            .subscribe(packetID: 1, topics: [.init("device/01S00A000000000/report")]),
            .suback(packetID: 1, codes: [0]),
            .pingreq, .pingresp, .disconnect,
        ]
        var decoder = MQTTDecoder()
        for packet in packets { decoder.feed(packet.encoded()) }
        for packet in packets { XCTAssertEqual(try decoder.next(), packet) }
        XCTAssertNil(try decoder.next())
        XCTAssertEqual(decoder.pending, 0)
    }

    func testAPacketArrivingByteByByte() throws {
        let report = [UInt8](repeating: 0x7B, count: 40_000)
        let wire = MQTTPacket.publish(.init(topic: "device/x/report", payload: report)).encoded() + MQTTPacket.pingresp.encoded()
        XCTAssertEqual(Array(wire[1...3]), [0xD1, 0xB8, 0x02], "40 017 bytes: a three-byte remaining length")
        var decoder = MQTTDecoder()
        var out: [MQTTPacket] = []
        for byte in wire {
            decoder.feed([byte])
            while let packet = try decoder.next() { out.append(packet) }
        }
        XCTAssertEqual(out, [.publish(.init(topic: "device/x/report", payload: report)), .pingresp])
    }

    func testAConnectWithAWillIsRead() throws {
        // What other clients send; the test broker must not trip over it.
        let body: [UInt8] = [0x00, 0x04] + bytes("MQTT") + [0x04, 0x06, 0x00, 0x3C, 0x00, 0x01] + bytes("c") + [0x00, 0x01] + bytes("w") + [0x00, 0x02] + bytes("by")
        var decoder = MQTTDecoder()
        decoder.feed([0x10, UInt8(body.count)] + body)
        XCTAssertEqual(try decoder.next(), .connect(.init(clientID: "c", keepAlive: 60)))
    }

    func testWhatIsNotMQTTIsRefused() {
        func decode(_ wire: [UInt8], limit: Int? = nil) throws -> MQTTPacket? {
            var decoder = MQTTDecoder()
            if let limit { decoder.maximumPacketSize = limit }
            decoder.feed(wire)
            return try decoder.next()
        }
        // A fifth length byte.
        XCTAssertThrowsError(try decode([0x30, 0xFF, 0xFF, 0xFF, 0xFF, 0x01])) { XCTAssertEqual($0 as? MQTTError, .malformed("remaining length longer than four bytes")) }
        // Packet types 0 and 15 are reserved.
        XCTAssertThrowsError(try decode([0x00, 0x00]))
        XCTAssertThrowsError(try decode([0xF0, 0x00]))
        // A CONNACK cut short, a string longer than its packet.
        XCTAssertThrowsError(try decode([0x20, 0x01, 0x00])) { XCTAssertEqual($0 as? MQTTError, .malformed("packet cut short")) }
        XCTAssertThrowsError(try decode([0x30, 0x03, 0x00, 0x09, 0x61])) { XCTAssertEqual($0 as? MQTTError, .malformed("string cut short")) }
        // Quality of service 3 does not exist.
        XCTAssertThrowsError(try decode([0x36, 0x05, 0x00, 0x01, 0x61, 0x00, 0x01]))
        // Another protocol level (MQTT 5).
        XCTAssertThrowsError(try decode([0x10, 12, 0x00, 0x04] + bytes("MQTT") + [0x05, 0x02, 0x00, 0x00, 0x00, 0x00]))
        // Larger than a printer would ever send: refused from the header alone.
        XCTAssertThrowsError(try decode([0x30, 0x80, 0x80, 0x80, 0x01], limit: 1 << 20)) { XCTAssertEqual($0 as? MQTTError, .tooLarge(2_097_152)) }
        // Half a packet is not an error, only not a packet yet.
        XCTAssertNil(try decode([0x30]))
        XCTAssertNil(try decode([0x30, 0x05, 0x00]))
    }
}

/// A stream that plays back what a broker would send and keeps what the
/// client wrote. Time passes only when a read waits.
final class ScriptedStream: ByteStream {
    var incoming: [[UInt8]] = []
    var written: [UInt8] = []
    var closed = false
    /// When the script runs out: the peer hangs up instead of staying quiet.
    var hangsUp = false
    var now = 0.0
    /// What arrives at a given time, for scripts that depend on the clock.
    var later: [(at: Double, bytes: [UInt8])] = []

    func read(max: Int, timeout: Double) throws -> [UInt8] {
        if let due = later.firstIndex(where: { $0.at <= now }) { return later.remove(at: due).bytes }
        if !incoming.isEmpty { return incoming.removeFirst() }
        if hangsUp { throw StreamError.closed }
        now += timeout
        return []
    }

    func write(_ bytes: [UInt8], timeout: Double) throws {
        if closed { throw StreamError.closed }
        written += bytes
    }

    func close() { closed = true }

    /// What the client wrote, as packets.
    func packets() throws -> [MQTTPacket] {
        var decoder = MQTTDecoder()
        decoder.feed(written)
        var out: [MQTTPacket] = []
        while let packet = try decoder.next() { out.append(packet) }
        return out
    }
}

/// The conversation: logging in, subscribing, receiving, keeping alive.
final class MQTTSessionTests: XCTestCase {
    func session(_ stream: ScriptedStream, keepAlive: Int = 30) -> MQTTSession {
        MQTTSession(stream: stream, keepAlive: keepAlive, clock: { stream.now })
    }

    func publish(_ topic: String, _ text: String, qos: UInt8 = 0, id: UInt16? = nil) -> [UInt8] {
        MQTTPacket.publish(.init(topic: topic, payload: Array(text.utf8), qos: qos, packetID: id)).encoded()
    }

    func testLoggingIn() throws {
        let stream = ScriptedStream()
        stream.incoming = [MQTTPacket.connack(sessionPresent: false, code: 0).encoded()]
        try session(stream).connect(clientID: "glance-1", username: "bblp", password: "12345678")
        XCTAssertEqual(try stream.packets(), [.connect(.init(clientID: "glance-1", username: "bblp", password: "12345678", keepAlive: 30, cleanSession: true))])
    }

    func testARefusedLoginCarriesTheBrokersCode() {
        for code in [UInt8(1), 4, 5] {
            let stream = ScriptedStream()
            stream.incoming = [MQTTPacket.connack(sessionPresent: false, code: code).encoded()]
            XCTAssertThrowsError(try session(stream).connect(clientID: "c", username: "bblp", password: "wrong")) {
                XCTAssertEqual($0 as? MQTTError, .refused(code))
            }
        }
    }

    func testABrokerThatNeverAnswersOrHangsUp() {
        let quiet = ScriptedStream()
        XCTAssertThrowsError(try session(quiet).connect(clientID: "c", username: nil, password: nil, timeout: 10)) {
            XCTAssertEqual($0 as? MQTTError, .timedOut("CONNECT"))
        }
        XCTAssertEqual(quiet.now, 10, accuracy: 0.01)

        let gone = ScriptedStream()
        gone.hangsUp = true
        XCTAssertThrowsError(try session(gone).connect(clientID: "c", username: nil, password: nil)) {
            XCTAssertEqual($0 as? StreamError, .closed)
        }
    }

    func testAnAnswerSplitAcrossReads() throws {
        let stream = ScriptedStream()
        stream.incoming = [[0x20], [0x02, 0x00], [0x00]]
        XCTAssertNoThrow(try session(stream).connect(clientID: "c", username: nil, password: nil))
    }

    func testSubscribing() throws {
        let stream = ScriptedStream()
        let mqtt = session(stream)
        // An acknowledgement for another packet is not the answer.
        stream.incoming = [MQTTPacket.suback(packetID: 9, codes: [0]).encoded() + MQTTPacket.suback(packetID: 1, codes: [0]).encoded()]
        try mqtt.subscribe("device/01S00A000000000/report")
        stream.incoming = [MQTTPacket.suback(packetID: 2, codes: [0x80]).encoded()]
        XCTAssertThrowsError(try mqtt.subscribe("device/other/report")) { XCTAssertEqual($0 as? MQTTError, .subscriptionRefused) }
        XCTAssertEqual(try stream.packets(), [
            .subscribe(packetID: 1, topics: [.init("device/01S00A000000000/report", qos: 0)]),
            .subscribe(packetID: 2, topics: [.init("device/other/report", qos: 0)]),
        ])
        XCTAssertThrowsError(try mqtt.subscribe("x", timeout: 3)) { XCTAssertEqual($0 as? MQTTError, .timedOut("SUBSCRIBE")) }
    }

    func testMessagesComeOutInOrderAlsoWhenTheyArriveTogetherOrEarly() throws {
        let stream = ScriptedStream()
        let mqtt = session(stream)
        // A report that arrives before the acknowledgement is kept.
        stream.incoming = [
            publish("t", "one") + MQTTPacket.suback(packetID: 1, codes: [0]).encoded() + publish("t", "two"),
            publish("u", "three"),
        ]
        try mqtt.subscribe("t")
        XCTAssertEqual(try mqtt.receive(timeout: 1), MQTTSession.Message(topic: "t", payload: Array("one".utf8)))
        XCTAssertEqual(try mqtt.receive(timeout: 1), MQTTSession.Message(topic: "t", payload: Array("two".utf8)))
        XCTAssertEqual(try mqtt.receive(timeout: 1), MQTTSession.Message(topic: "u", payload: Array("three".utf8)))
        XCTAssertNil(try mqtt.receive(timeout: 1))
        XCTAssertEqual(mqtt.bytesReceived, 8 + 5 + 8 + 10)
    }

    func testAMessageAtQualityOneIsAcknowledged() throws {
        let stream = ScriptedStream()
        let mqtt = session(stream)
        stream.incoming = [publish("t", "x", qos: 1, id: 513)]
        XCTAssertEqual(try mqtt.receive(timeout: 1)?.payload, [0x78])
        XCTAssertEqual(try stream.packets(), [.puback(packetID: 513)])
    }

    func testPublishingIsOnePacketAtQualityZero() throws {
        let stream = ScriptedStream()
        try session(stream).publish("device/01S00A000000000/request", Array("{}".utf8))
        XCTAssertEqual(try stream.packets(), [.publish(.init(topic: "device/01S00A000000000/request", payload: Array("{}".utf8), qos: 0))])
    }

    func testItPingsWhenItHasNothingToSay() throws {
        let stream = ScriptedStream()
        let mqtt = session(stream, keepAlive: 30)
        XCTAssertNil(try mqtt.receive(timeout: 14))
        XCTAssertEqual(try stream.packets(), [], "not before half the keep-alive")
        // The broker answers each ping, so the connection is not silent.
        stream.later = [(15, MQTTPacket.pingresp.encoded()), (30, MQTTPacket.pingresp.encoded()), (45, MQTTPacket.pingresp.encoded())]
        XCTAssertNil(try mqtt.receive(timeout: 40))
        XCTAssertEqual(try stream.packets(), [.pingreq, .pingreq, .pingreq], "at 15, 30 and 45 s")
    }

    func testAConnectionThatSaysNothingForOneAndAHalfKeepAlivesIsSilent() {
        let stream = ScriptedStream()
        let mqtt = session(stream, keepAlive: 30)
        XCTAssertThrowsError(try mqtt.receive(timeout: 600)) { XCTAssertEqual($0 as? MQTTError, .silent) }
        XCTAssertEqual(stream.now, 46, accuracy: 1.01)
        XCTAssertEqual(try? stream.packets(), [.pingreq, .pingreq, .pingreq], "it asked before giving up")
    }

    func testReportsCountAsLife() throws {
        let stream = ScriptedStream()
        let mqtt = session(stream, keepAlive: 30)
        // A printer that reports every 20 s and never answers a ping.
        stream.later = (1...6).map { (Double($0) * 20, publish("t", "r\($0)")) }
        var got: [String] = []
        while stream.now < 125 {
            if let message = try mqtt.receive(timeout: 5) { got.append(String(decoding: message.payload, as: UTF8.self)) }
        }
        XCTAssertEqual(got, ["r1", "r2", "r3", "r4", "r5", "r6"])
    }

    func testGoodbyeClosesTheStream() throws {
        let stream = ScriptedStream()
        session(stream).disconnect()
        XCTAssertEqual(stream.written, [0xE0, 0x00])
        XCTAssertTrue(stream.closed)
    }

    func testAPeerThatHangsUpEndsTheWait() {
        let stream = ScriptedStream()
        stream.hangsUp = true
        XCTAssertThrowsError(try session(stream).receive(timeout: 5)) { XCTAssertEqual($0 as? StreamError, .closed) }
    }

    func testGarbageEndsTheSession() {
        let stream = ScriptedStream()
        // Packet type 15 is reserved: whatever this is, it is not a broker.
        stream.incoming = [[0xF0, 0x00]]
        XCTAssertThrowsError(try session(stream).receive(timeout: 5)) {
            guard case MQTTError.malformed? = $0 as? MQTTError else { return XCTFail("\($0)") }
        }
    }
}
