import Foundation

/// The part of MQTT 3.1.1 a status reader needs: connect with a user and
/// password, subscribe, publish at quality 0, ping. Encoding and decoding
/// of both directions, so the test broker speaks through the same codec
/// (its bytes are checked against the specification's examples).
///
/// MQTT Version 3.1.1, OASIS Standard, 29 October 2014.
public enum MQTTPacket: Equatable, Sendable {
    case connect(Connect)
    case connack(sessionPresent: Bool, code: UInt8)
    case publish(Publish)
    case puback(packetID: UInt16)
    case subscribe(packetID: UInt16, topics: [Subscription])
    case suback(packetID: UInt16, codes: [UInt8])
    case pingreq
    case pingresp
    case disconnect

    public struct Connect: Equatable, Sendable {
        public var clientID: String
        public var username: String?
        public var password: String?
        /// Seconds; 0 turns the keep-alive off.
        public var keepAlive: UInt16
        public var cleanSession: Bool

        public init(clientID: String, username: String? = nil, password: String? = nil, keepAlive: UInt16 = 30, cleanSession: Bool = true) {
            self.clientID = clientID
            self.username = username
            self.password = password
            self.keepAlive = keepAlive
            self.cleanSession = cleanSession
        }
    }

    public struct Publish: Equatable, Sendable {
        public var topic: String
        public var payload: [UInt8]
        public var qos: UInt8
        public var retain: Bool
        public var duplicate: Bool
        /// Present when `qos` is above 0.
        public var packetID: UInt16?

        public init(topic: String, payload: [UInt8], qos: UInt8 = 0, retain: Bool = false, duplicate: Bool = false, packetID: UInt16? = nil) {
            self.topic = topic
            self.payload = payload
            self.qos = qos
            self.retain = retain
            self.duplicate = duplicate
            self.packetID = packetID
        }
    }

    public struct Subscription: Equatable, Sendable {
        public var topic: String
        public var qos: UInt8

        public init(_ topic: String, qos: UInt8 = 0) {
            self.topic = topic
            self.qos = qos
        }
    }

    /// CONNACK return codes (section 3.2.2.3).
    public static let accepted: UInt8 = 0
    public static let badUserOrPassword: UInt8 = 4
    public static let notAuthorized: UInt8 = 5
    /// SUBACK return code for a refused subscription (section 3.9.3).
    public static let subscriptionFailed: UInt8 = 0x80

    // MARK: Encoding

    /// The packet's bytes on the wire.
    public func encoded() -> [UInt8] {
        switch self {
        case .connect(let c):
            var body = MQTTCodec.string("MQTT") + [4]
            var flags: UInt8 = c.cleanSession ? 0x02 : 0
            if c.username != nil { flags |= 0x80 }
            if c.password != nil { flags |= 0x40 }
            body += [flags, UInt8(c.keepAlive >> 8), UInt8(c.keepAlive & 0xFF)]
            body += MQTTCodec.string(c.clientID)
            if let user = c.username { body += MQTTCodec.string(user) }
            if let password = c.password { body += MQTTCodec.string(password) }
            return MQTTCodec.frame(0x10, body)
        case .connack(let present, let code):
            return MQTTCodec.frame(0x20, [present ? 1 : 0, code])
        case .publish(let p):
            var header: UInt8 = 0x30 | (min(p.qos, 2) << 1)
            if p.retain { header |= 0x01 }
            if p.duplicate { header |= 0x08 }
            var body = MQTTCodec.string(p.topic)
            if p.qos > 0 {
                let id = p.packetID ?? 1
                body += [UInt8(id >> 8), UInt8(id & 0xFF)]
            }
            return MQTTCodec.frame(header, body + p.payload)
        case .puback(let id):
            return MQTTCodec.frame(0x40, [UInt8(id >> 8), UInt8(id & 0xFF)])
        case .subscribe(let id, let topics):
            var body: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF)]
            for t in topics { body += MQTTCodec.string(t.topic) + [t.qos] }
            // The reserved flag bits of SUBSCRIBE must be 0010.
            return MQTTCodec.frame(0x82, body)
        case .suback(let id, let codes):
            return MQTTCodec.frame(0x90, [UInt8(id >> 8), UInt8(id & 0xFF)] + codes)
        case .pingreq: return [0xC0, 0]
        case .pingresp: return [0xD0, 0]
        case .disconnect: return [0xE0, 0]
        }
    }
}

public enum MQTTError: Error, Equatable, CustomStringConvertible {
    /// Bytes that are not MQTT 3.1.1, with what was wrong.
    case malformed(String)
    /// A packet longer than the decoder accepts.
    case tooLarge(Int)
    /// The broker answered CONNECT with this return code.
    case refused(UInt8)
    case subscriptionRefused
    /// Nothing arrived for longer than the keep-alive allows.
    case silent
    /// The broker did not answer in time.
    case timedOut(String)

    public var description: String {
        switch self {
        case .malformed(let why): return "not MQTT: \(why)"
        case .tooLarge(let n): return "a packet of \(n) bytes is larger than accepted"
        case .refused(let code): return "the broker refused the connection (code \(code))"
        case .subscriptionRefused: return "the broker refused the subscription"
        case .silent: return "the connection went silent"
        case .timedOut(let what): return "no answer to \(what)"
        }
    }
}

enum MQTTCodec {
    /// A length-prefixed UTF-8 string (section 1.5.3).
    static func string(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8.prefix(65535))
        return [UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)] + bytes
    }

    /// The "remaining length" of the fixed header: seven bits per byte,
    /// least significant first, the top bit meaning more follow (section 2.2.3).
    static func remainingLength(_ value: Int) -> [UInt8] {
        var out: [UInt8] = []
        var n = max(0, value)
        repeat {
            var byte = UInt8(n % 128)
            n /= 128
            if n > 0 { byte |= 0x80 }
            out.append(byte)
        } while n > 0
        return out
    }

    static func frame(_ header: UInt8, _ body: [UInt8]) -> [UInt8] {
        [header] + remainingLength(body.count) + body
    }
}

/// Cuts a byte stream into packets. Feed it what arrives; take packets
/// until it has none.
public struct MQTTDecoder: Sendable {
    /// Status reports are tens of kilobytes; anything far beyond that is
    /// not a printer talking.
    public var maximumPacketSize = 4 << 20
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) {
        buffer += bytes
    }

    /// Bytes waiting for the rest of their packet.
    public var pending: Int { buffer.count }

    /// The next complete packet, or nil when more bytes are needed.
    public mutating func next() throws -> MQTTPacket? {
        guard buffer.count >= 2 else { return nil }
        var length = 0
        var used = 1
        var shift = 0
        while true {
            guard used < buffer.count else { return nil }
            let byte = buffer[used]
            length |= Int(byte & 0x7F) << shift
            used += 1
            if byte & 0x80 == 0 { break }
            shift += 7
            if shift > 21 { throw MQTTError.malformed("remaining length longer than four bytes") }
        }
        guard length <= maximumPacketSize else { throw MQTTError.tooLarge(length) }
        guard buffer.count >= used + length else { return nil }
        let header = buffer[0]
        let body = Array(buffer[used..<(used + length)])
        buffer.removeFirst(used + length)
        return try MQTTDecoder.packet(header: header, body: body)
    }

    static func packet(header: UInt8, body: [UInt8]) throws -> MQTTPacket {
        var reader = Reader(body)
        switch header >> 4 {
        case 1:
            guard try reader.string() == "MQTT", try reader.byte() == 4 else { throw MQTTError.malformed("not protocol level 4") }
            let flags = try reader.byte()
            let keepAlive = try reader.word()
            let clientID = try reader.string()
            if flags & 0x04 != 0 {
                // A will: topic and message, which this reader has no use for.
                _ = try reader.string()
                _ = try reader.string()
            }
            let user = flags & 0x80 != 0 ? try reader.string() : nil
            let password = flags & 0x40 != 0 ? try reader.string() : nil
            return .connect(.init(clientID: clientID, username: user, password: password, keepAlive: keepAlive, cleanSession: flags & 0x02 != 0))
        case 2:
            let present = try reader.byte()
            return .connack(sessionPresent: present & 1 == 1, code: try reader.byte())
        case 3:
            let qos = (header >> 1) & 0x03
            guard qos < 3 else { throw MQTTError.malformed("quality of service 3") }
            let topic = try reader.string()
            let id = qos > 0 ? try reader.word() : nil
            return .publish(.init(topic: topic, payload: reader.rest(), qos: qos, retain: header & 0x01 != 0, duplicate: header & 0x08 != 0, packetID: id))
        case 4:
            return .puback(packetID: try reader.word())
        case 8:
            let id = try reader.word()
            var topics: [MQTTPacket.Subscription] = []
            while !reader.isAtEnd {
                let topic = try reader.string()
                topics.append(.init(topic, qos: try reader.byte()))
            }
            return .subscribe(packetID: id, topics: topics)
        case 9:
            let id = try reader.word()
            return .suback(packetID: id, codes: reader.rest())
        case 12: return .pingreq
        case 13: return .pingresp
        case 14: return .disconnect
        default:
            throw MQTTError.malformed("packet type \(header >> 4)")
        }
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var isAtEnd: Bool { at >= bytes.count }

        mutating func byte() throws -> UInt8 {
            guard at < bytes.count else { throw MQTTError.malformed("packet cut short") }
            defer { at += 1 }
            return bytes[at]
        }

        mutating func word() throws -> UInt16 {
            let high = try byte(), low = try byte()
            return UInt16(high) << 8 | UInt16(low)
        }

        mutating func string() throws -> String {
            let count = Int(try word())
            guard at + count <= bytes.count else { throw MQTTError.malformed("string cut short") }
            defer { at += count }
            return String(decoding: bytes[at..<(at + count)], as: UTF8.self)
        }

        mutating func rest() -> [UInt8] {
            defer { at = bytes.count }
            return Array(bytes[min(at, bytes.count)...])
        }
    }
}
