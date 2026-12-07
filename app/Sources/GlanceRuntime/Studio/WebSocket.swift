import Foundation
import GlanceControl

/// RFC 6455 framing over a byte connection: the server side for the studio,
/// and a small client for tests and tools. Only what a browser needs:
/// text and binary messages, fragmentation, ping/pong and close.
final class WebSocket: @unchecked Sendable {
    enum Message: Equatable {
        case text(String)
        case binary([UInt8])
    }

    enum ReadResult: Equatable {
        case message(Message)
        case timeout
        case closed
    }

    /// The bytes underneath: an `HTTPConnection` on the server, a socket in tests.
    struct Transport {
        var read: (_ timeout: Double) -> HTTPConnection.ReadResult
        var write: (Data) -> Bool
        var close: () -> Void
    }

    static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    /// Messages above this close the connection (1009). Commands are tiny.
    var maxMessage = 1 << 20

    private let transport: Transport
    /// Servers send unmasked and require masked frames; clients the reverse.
    private let isServer: Bool
    private var buffer: [UInt8] = []
    private var fragments: [UInt8] = []
    private var fragmentOpcode: UInt8 = 0
    private let lock = NSLock()
    private var closeSent = false

    init(transport: Transport, isServer: Bool) {
        self.transport = transport
        self.isServer = isServer
    }

    convenience init(connection: HTTPConnection) {
        self.init(transport: Transport(read: { connection.read(timeout: $0) }, write: { connection.write($0) },
                                       close: { connection.close() }), isServer: true)
    }

    // MARK: Handshake

    /// `Sec-WebSocket-Accept` for a client key.
    static func acceptValue(for key: String) -> String {
        Data(SHA1.hash(Array((key + guid).utf8))).base64EncodedString()
    }

    enum Handshake {
        case accept(HTTPResponse)
        case reject(HTTPResponse)
    }

    /// The 101 reply for a valid upgrade request, or an error response.
    static func handshake(_ request: HTTPRequest) -> Handshake {
        guard request.method == "GET",
              request.headers["upgrade"]?.lowercased() == "websocket",
              request.headers["connection"]?.lowercased().contains("upgrade") == true,
              let key = request.headers["sec-websocket-key"], !key.isEmpty else {
            return .reject(.error(400, "expected a WebSocket upgrade"))
        }
        guard request.headers["sec-websocket-version"] == "13" else {
            var r = HTTPResponse.error(426, "WebSocket version 13 only")
            r.headers.append(("Sec-WebSocket-Version", "13"))
            return .reject(r)
        }
        return .accept(HTTPResponse(status: 101, headers: [
            ("Upgrade", "websocket"), ("Connection", "Upgrade"), ("Sec-WebSocket-Accept", acceptValue(for: key)),
        ]))
    }

    // MARK: Sending (any thread)

    @discardableResult
    func send(text: String) -> Bool { send(opcode: 1, Array(text.utf8)) }

    @discardableResult
    func send(binary: [UInt8]) -> Bool { send(opcode: 2, binary) }

    /// Sends a close frame (once) and shuts the transport down.
    func close(code: UInt16 = 1000, reason: String = "") {
        lock.lock()
        let first = !closeSent
        closeSent = true
        lock.unlock()
        if first { _ = send(opcode: 8, [UInt8(code >> 8), UInt8(code & 0xFF)] + Array(reason.utf8.prefix(120)), force: true) }
        transport.close()
    }

    @discardableResult
    private func send(opcode: UInt8, _ payload: [UInt8], force: Bool = false) -> Bool {
        if !force {
            lock.lock()
            let closed = closeSent
            lock.unlock()
            if closed { return false }
        }
        var frame: [UInt8] = [0x80 | opcode]
        let maskBit: UInt8 = isServer ? 0 : 0x80
        let n = payload.count
        if n < 126 {
            frame.append(maskBit | UInt8(n))
        } else if n < 65536 {
            frame += [maskBit | 126, UInt8(n >> 8), UInt8(n & 0xFF)]
        } else {
            frame.append(maskBit | 127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((n >> shift) & 0xFF)) }
        }
        if isServer {
            frame += payload
        } else {
            let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
            frame += mask
            frame.reserveCapacity(frame.count + n)
            for i in 0..<n { frame.append(payload[i] ^ mask[i & 3]) }
        }
        return transport.write(Data(frame))
    }

    // MARK: Receiving (one thread)

    /// The next message. Control frames are answered on the way; `timeout`
    /// is how long to wait for bytes at a time.
    func receive(timeout: Double) -> ReadResult {
        while true {
            switch parseFrame() {
            case .frame(let fin, let opcode, let payload):
                switch opcode {
                case 0x8:
                    close(code: 1000)
                    return .closed
                case 0x9:
                    _ = send(opcode: 0xA, payload)
                    continue
                case 0xA:
                    continue
                case 0x0:
                    guard fragmentOpcode != 0 else { close(code: 1002); return .closed }
                    fragments += payload
                    if fragments.count > maxMessage { close(code: 1009); return .closed }
                    guard fin else { continue }
                    let op = fragmentOpcode, data = fragments
                    fragmentOpcode = 0
                    fragments = []
                    guard let m = message(op, data) else { close(code: 1007); return .closed }
                    return .message(m)
                case 0x1, 0x2:
                    if !fin {
                        fragmentOpcode = opcode
                        fragments = payload
                        continue
                    }
                    guard let m = message(opcode, payload) else { close(code: 1007); return .closed }
                    return .message(m)
                default:
                    close(code: 1002)
                    return .closed
                }
            case .needMore:
                switch transport.read(timeout) {
                case .data(let bytes): buffer += bytes
                case .timeout: return .timeout
                case .closed: return .closed
                }
            case .invalid(let code):
                close(code: code)
                return .closed
            }
        }
    }

    private func message(_ opcode: UInt8, _ payload: [UInt8]) -> Message? {
        if opcode == 2 { return .binary(payload) }
        guard let s = String(bytes: payload, encoding: .utf8) else { return nil }
        return .text(s)
    }

    private enum Parse {
        case frame(fin: Bool, opcode: UInt8, payload: [UInt8])
        case needMore
        case invalid(UInt16)
    }

    private func parseFrame() -> Parse {
        guard buffer.count >= 2 else { return .needMore }
        let fin = buffer[0] & 0x80 != 0
        let opcode = buffer[0] & 0x0F
        if buffer[0] & 0x70 != 0 { return .invalid(1002) }
        let masked = buffer[1] & 0x80 != 0
        if masked != isServer { return .invalid(1002) }
        var length = Int(buffer[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard buffer.count >= 4 else { return .needMore }
            length = Int(buffer[2]) << 8 | Int(buffer[3])
            offset = 4
        } else if length == 127 {
            guard buffer.count >= 10 else { return .needMore }
            length = 0
            for i in 2..<10 { length = length << 8 | Int(buffer[i]) }
            offset = 10
            if length < 0 { return .invalid(1009) }
        }
        if length > maxMessage { return .invalid(1009) }
        if opcode >= 8, length > 125 || !fin { return .invalid(1002) }
        let maskOffset = offset
        if masked { offset += 4 }
        guard buffer.count >= offset + length else { return .needMore }
        var payload = Array(buffer[offset..<offset + length])
        if masked {
            let mask = Array(buffer[maskOffset..<maskOffset + 4])
            for i in 0..<payload.count { payload[i] ^= mask[i & 3] }
        }
        buffer.removeFirst(offset + length)
        return .frame(fin: fin, opcode: opcode, payload: payload)
    }
}

/// SHA-1, for the WebSocket handshake only (not for anything secret).
enum SHA1 {
    static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
        var m = message
        let bitLength = UInt64(message.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { m.append(UInt8((bitLength >> UInt64(shift)) & 0xFF)) }
        var w = [UInt32](repeating: 0, count: 80)
        for chunk in stride(from: 0, to: m.count, by: 64) {
            for i in 0..<16 {
                let b = chunk + i * 4
                w[i] = UInt32(m[b]) << 24 | UInt32(m[b + 1]) << 16 | UInt32(m[b + 2]) << 8 | UInt32(m[b + 3])
            }
            for i in 16..<80 {
                let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
                w[i] = x << 1 | x >> 31
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
            for i in 0..<80 {
                let f: UInt32, k: UInt32
                switch i {
                case 0..<20: f = (b & c) | (~b & d); k = 0x5A82_7999
                case 20..<40: f = b ^ c ^ d; k = 0x6ED9_EBA1
                case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1B_BCDC
                default: f = b ^ c ^ d; k = 0xCA62_C1D6
                }
                let t = (a << 5 | a >> 27) &+ f &+ e &+ k &+ w[i]
                e = d
                d = c
                c = b << 30 | b >> 2
                b = a
                a = t
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e
        }
        return h.flatMap { v in [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    }
}
