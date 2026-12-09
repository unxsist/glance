import Foundation

/// Constants and messages of the wireless link (docs/wireless.md). The
/// firmware's twin is firmware/lib/glance_net/src/gn_link.c.
public enum WirelessWire {
    /// UDP discovery and the host's TCP listener.
    public static let defaultPort: UInt16 = 47478
    /// The link's version. HELLO1 and HELLO2 begin with the same six bytes
    /// in every version (magic, version, flags or status), so each side
    /// reads the other's version before anything else and says so when they
    /// differ; there is no fallback to an older version.
    public static let version: UInt8 = 1
    /// HELLO2 statuses.
    public static let statusOK: UInt8 = 0
    public static let statusUnknownBoard: UInt8 = 1
    public static let statusRefused: UInt8 = 2
    /// The host speaks another version (its own is in byte 4).
    public static let statusVersion: UInt8 = 3
    /// The six bytes every version keeps.
    static let headerSize = 6
    /// Discovery (query and offer) stays version 1 whatever the link's
    /// version: a board and a host of different link versions still find
    /// each other, so the handshake can tell them which one to update.
    public static let discoveryVersion: UInt8 = 1
    public static let keySize = 32
    public static let tagSize = 16
    public static let recordMax = 4096
    public static let recordOverhead = 2 + tagSize
    public static let querySize = 24
    public static let offerSize = 38
    public static let hello1Size = 32
    public static let hello2Size = 38
    public static let finishSize = 16
    static let discoveryMagic = Array("GLNC".utf8)
    static let linkMagic = Array("GLNK".utf8)

    /// HMAC(K, "glance key id"), first 4 bytes: a public fingerprint of a
    /// pairing key, so a host can tell whether a board holds its key.
    public static func keyID(_ key: [UInt8]) -> [UInt8] {
        Array(GlanceCrypto.hmacSHA256(key: key, Array("glance key id".utf8)).prefix(4))
    }

    // MARK: Discovery

    /// A board looking for its host: magic, version, type 1, uid, nonce, key id.
    public struct Query: Equatable, Sendable {
        public var uid: [UInt8]
        public var nonce: [UInt8]
        public var keyID: [UInt8]

        public init(uid: [UInt8], nonce: [UInt8], keyID: [UInt8]) {
            self.uid = uid
            self.nonce = nonce
            self.keyID = keyID
        }

        public var bytes: [UInt8] { discoveryMagic + [discoveryVersion, 1] + uid + nonce + keyID }

        public init?(_ b: [UInt8]) {
            guard b.count >= querySize, Array(b[0..<4]) == discoveryMagic, b[4] == discoveryVersion, b[5] == 1 else { return nil }
            uid = Array(b[6..<12])
            nonce = Array(b[12..<20])
            keyID = Array(b[20..<24])
        }
    }

    /// The host's answer, sent to the query's source: the TCP port to dial,
    /// with a tag that only the pairing key makes.
    public static func offer(key: [UInt8], uid: [UInt8], nonce: [UInt8], port: UInt16) -> [UInt8] {
        let head = discoveryMagic + [discoveryVersion, 2] + uid + nonce + [UInt8(port & 0xFF), UInt8(port >> 8)]
        return head + offerTag(key: key, head)
    }

    /// The board's check of an offer: returns the port, or nil.
    public static func checkOffer(_ b: [UInt8], key: [UInt8], uid: [UInt8], nonce: [UInt8]) -> UInt16? {
        guard b.count == offerSize, Array(b[0..<4]) == discoveryMagic, b[4] == discoveryVersion, b[5] == 2,
              Array(b[6..<12]) == uid, Array(b[12..<20]) == nonce,
              GlanceCrypto.constantTimeEqual(offerTag(key: key, Array(b[0..<22])), Array(b[22..<38])) else { return nil }
        let port = UInt16(b[20]) | UInt16(b[21]) << 8
        return port == 0 ? nil : port
    }

    static func offerTag(key: [UInt8], _ head: [UInt8]) -> [UInt8] {
        Array(GlanceCrypto.hmacSHA256(key: key, Array("glance offer".utf8) + head).prefix(tagSize))
    }
}

/// One end of the encrypted link: the handshake that proves both ends hold
/// the pairing key, then records (`len:u16 | ChaCha20-Poly1305 ciphertext |
/// tag`) carrying the ordinary Glance byte stream. Bytes in through `push`,
/// bytes out through the returned `Output`. Not thread-safe; one owner.
public final class SecureChannel {
    public enum Role: Sendable { case board, host }

    public enum State: Equatable, Sendable {
        /// Waiting for the peer's handshake message.
        case handshaking
        /// Records flow.
        case open
        case failed(Failure)
    }

    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        /// A handshake message that is not one.
        case protocolError
        /// The host does not know this board (or holds another key for it).
        case unknownBoard
        /// The host refused the connection (busy, rate limited).
        case refused
        /// A tag did not verify: the other end lacks the key, or the bytes were changed.
        case authentication
        /// A record with a bad length or tag: tampering, replay, reordering or loss.
        case badRecord
        /// The peer speaks another version of the link (its version is
        /// given). The board's firmware or Glance needs an update.
        case versionMismatch(UInt8)

        public var description: String {
            switch self {
            case .versionMismatch(let v):
                if v == WirelessWire.version { return "the other end does not speak Wi-Fi link version \(v)" }
                return "the other end speaks Wi-Fi link version \(v), this end \(WirelessWire.version)"
            case .protocolError: return "not a Glance wireless handshake"
            case .unknownBoard: return "the host does not know this board"
            case .refused: return "the host refused the connection"
            case .authentication: return "pairing key check failed"
            case .badRecord: return "a record failed its check (damaged, replayed or out of order)"
            }
        }
    }

    /// What one `push` produced.
    public struct Output {
        /// Bytes for the peer (handshake replies).
        public var send: [UInt8] = []
        /// Plaintext from verified records, in order.
        public var delivered: [UInt8] = []
    }

    public let role: Role
    public private(set) var state: State = .handshaking
    /// The board's uid (the host learns it from HELLO1).
    public private(set) var uid: [UInt8] = []
    public private(set) var recordsIn = 0
    public private(set) var recordsOut = 0
    /// The version in the peer's first handshake message, once read.
    public private(set) var peerVersion: UInt8?

    private var key: [UInt8] = []
    private var confirmKey: [UInt8] = []
    private var sendKey: [UInt8] = []
    private var recvKey: [UInt8] = []
    private var sendSeq: UInt64 = 0
    private var recvSeq: UInt64 = 0
    private var hello1: [UInt8] = []
    private var hello2: [UInt8] = []
    private var hostNonce: [UInt8] = []
    private var awaitingFinish = false
    private var rx: [UInt8] = []
    /// Host role: the pairing key of a board, by uid.
    private var lookup: (([UInt8]) -> [UInt8]?)?

    private init(role: Role) { self.role = role }

    /// Board role: returns the channel and HELLO1 to send.
    public static func board(key: [UInt8], uid: [UInt8], nonce: [UInt8] = GlanceCrypto.secureRandomBytes(16)) -> (SecureChannel, [UInt8]) {
        precondition(key.count == 32 && uid.count == 6 && nonce.count == 16)
        let c = SecureChannel(role: .board)
        c.key = key
        c.uid = uid
        c.hello1 = WirelessWire.linkMagic + [WirelessWire.version, 0] + uid + WirelessWire.keyID(key) + nonce
        return (c, c.hello1)
    }

    /// Host role: waits for HELLO1; `lookup` gives the key for a uid.
    public static func host(nonce: [UInt8] = GlanceCrypto.secureRandomBytes(16), lookup: @escaping ([UInt8]) -> [UInt8]?) -> SecureChannel {
        precondition(nonce.count == 16)
        let c = SecureChannel(role: .host)
        c.hostNonce = nonce
        c.lookup = lookup
        return c
    }

    /// Feeds bytes from the peer. After a failure, does nothing more; close
    /// the connection.
    @discardableResult
    public func push(_ bytes: [UInt8]) -> Output {
        var out = Output()
        var i = 0
        while i < bytes.count {
            if case .failed = state { break }
            let need = wanted()
            let n = min(need - rx.count, bytes.count - i)
            rx += bytes[i..<(i + n)]
            i += n
            guard rx.count == need else { continue }
            if state == .handshaking, !awaitingFinish, need == WirelessWire.headerSize {
                checkHeader(&out)
                continue
            }
            if state == .open, need == 2 {
                let body = Int(rx[0]) | Int(rx[1]) << 8
                if body == 0 || body > WirelessWire.recordMax { fail(.badRecord); break }
                continue
            }
            let message = rx
            rx.removeAll(keepingCapacity: true)
            switch state {
            case .handshaking:
                if role == .board { boardGotHello2(message, &out) }
                else if awaitingFinish { hostGotFinish(message) }
                else { hostGotHello1(message, &out) }
            case .open:
                openRecord(message, &out)
            case .failed:
                break
            }
        }
        return out
    }

    /// Seals plaintext into records of up to 4096 bytes. Only when open.
    public func seal(_ plaintext: [UInt8]) -> [UInt8] {
        guard state == .open else { return [] }
        var out = [UInt8]()
        out.reserveCapacity(plaintext.count + (plaintext.count / WirelessWire.recordMax + 1) * WirelessWire.recordOverhead)
        var at = 0
        while at < plaintext.count {
            let n = min(WirelessWire.recordMax, plaintext.count - at)
            let header: [UInt8] = [UInt8(n & 0xFF), UInt8(n >> 8)]
            let sealed = GlanceCrypto.seal(key: sendKey, nonce: SecureChannel.nonce(sendSeq), aad: header, Array(plaintext[at..<(at + n)]))
            sendSeq += 1
            recordsOut += 1
            out += header
            out += sealed.ciphertext
            out += sealed.tag
            at += n
        }
        return out
    }

    /// The failure, if any.
    public var failure: Failure? {
        if case .failed(let f) = state { return f }
        return nil
    }

    // MARK: - Internals

    private func wanted() -> Int {
        switch state {
        case .handshaking:
            if awaitingFinish { return WirelessWire.finishSize }
            if rx.count < WirelessWire.headerSize { return WirelessWire.headerSize }
            return role == .board ? WirelessWire.hello2Size : WirelessWire.hello1Size
        case .open:
            if rx.count < 2 { return 2 }
            return 2 + (Int(rx[0]) | Int(rx[1]) << 8) + WirelessWire.tagSize
        case .failed:
            return 0
        }
    }

    private func fail(_ f: Failure) {
        state = .failed(f)
        key = []; confirmKey = []; sendKey = []; recvKey = []
        rx = []
    }

    static func nonce(_ seq: UInt64) -> [UInt8] {
        [0, 0, 0, 0] + (0..<8).map { UInt8(truncatingIfNeeded: seq >> (8 * UInt64($0))) }
    }

    private func derive(boardNonce: [UInt8], hostNonce: [UInt8]) {
        let okm = GlanceCrypto.hkdfSHA256(ikm: key, salt: boardNonce + hostNonce, info: Array("glance wifi v1".utf8) + uid, count: 96)
        confirmKey = Array(okm[0..<32])
        let b2h = Array(okm[32..<64]), h2b = Array(okm[64..<96])
        sendKey = role == .board ? b2h : h2b
        recvKey = role == .board ? h2b : b2h
        sendSeq = 0
        recvSeq = 0
    }

    private func confirmTag(host: Bool) -> [UInt8] {
        let transcript = host
            ? Array("host".utf8) + hello1 + Array(hello2.prefix(WirelessWire.hello2Size - WirelessWire.tagSize))
            : Array("board".utf8) + hello1 + hello2
        return Array(GlanceCrypto.hmacSHA256(key: confirmKey, transcript).prefix(WirelessWire.tagSize))
    }

    /// The first six bytes of HELLO1 or HELLO2: magic and version, which
    /// every version keeps in place. A host answers a board of another
    /// version with HELLO2 status 3 and its own version, so the board can
    /// say which side needs an update.
    private func checkHeader(_ out: inout Output) {
        guard Array(rx[0..<4]) == WirelessWire.linkMagic else { return fail(.protocolError) }
        let v = rx[4]
        peerVersion = v
        guard v != WirelessWire.version || (role == .board && rx[5] == WirelessWire.statusVersion) else { return }
        if role == .host {
            out.send += WirelessWire.linkMagic + [WirelessWire.version, WirelessWire.statusVersion]
                + [UInt8](repeating: 0, count: WirelessWire.hello2Size - WirelessWire.headerSize)
        }
        fail(.versionMismatch(v))
    }

    private func boardGotHello2(_ m: [UInt8], _ out: inout Output) {
        if m[5] == WirelessWire.statusUnknownBoard { return fail(.unknownBoard) }
        guard m[5] == WirelessWire.statusOK else { return fail(.refused) }
        hello2 = m
        derive(boardNonce: Array(hello1[16..<32]), hostNonce: Array(m[6..<22]))
        guard GlanceCrypto.constantTimeEqual(confirmTag(host: true), Array(m[22..<38])) else { return fail(.authentication) }
        out.send += confirmTag(host: false)
        state = .open
    }

    private func hostGotHello1(_ m: [UInt8], _ out: inout Output) {
        hello1 = m
        uid = Array(m[6..<12])
        var reply = WirelessWire.linkMagic + [WirelessWire.version, WirelessWire.statusOK] + hostNonce
        guard let k = lookup?(uid), k.count == 32, GlanceCrypto.constantTimeEqual(WirelessWire.keyID(k), Array(m[12..<16])) else {
            reply[5] = WirelessWire.statusUnknownBoard
            out.send += reply + [UInt8](repeating: 0, count: WirelessWire.tagSize)
            return fail(.unknownBoard)
        }
        key = k
        hello2 = reply + [UInt8](repeating: 0, count: WirelessWire.tagSize)
        derive(boardNonce: Array(m[16..<32]), hostNonce: hostNonce)
        let tag = confirmTag(host: true)
        hello2 = reply + tag
        out.send += hello2
        awaitingFinish = true
    }

    private func hostGotFinish(_ m: [UInt8]) {
        guard GlanceCrypto.constantTimeEqual(confirmTag(host: false), m) else { return fail(.authentication) }
        awaitingFinish = false
        state = .open
    }

    private func openRecord(_ m: [UInt8], _ out: inout Output) {
        let n = m.count - 2 - WirelessWire.tagSize
        guard let body = GlanceCrypto.open(key: recvKey, nonce: SecureChannel.nonce(recvSeq), aad: Array(m[0..<2]),
                                           ciphertext: Array(m[2..<(2 + n)]), tag: Array(m[(2 + n)...])) else { return fail(.badRecord) }
        recvSeq += 1
        recordsIn += 1
        out.delivered += body
    }
}

/// The NET_JOIN payload: what pairing over USB stores on a board
/// (docs/wireless.md, "Messages").
public struct WirelessJoin: Equatable, Sendable {
    public var ssid: String
    public var password: String
    public var key: [UInt8]
    /// The host's discovery port.
    public var port: UInt16
    /// Host addresses the board queries directly (IPv4, dotted).
    public var hints: [String]

    public init(ssid: String, password: String, key: [UInt8], port: UInt16 = WirelessWire.defaultPort, hints: [String] = []) {
        self.ssid = ssid
        self.password = password
        self.key = key
        self.port = port
        self.hints = hints
    }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case ssid, password, key, hints
        public var description: String {
            switch self {
            case .ssid: return "the network name must be 1 to 32 bytes"
            case .password: return "the password must be empty (open network) or 8 to 64 bytes"
            case .key: return "the pairing key must be 32 bytes, not all zero"
            case .hints: return "at most 4 host addresses, each IPv4 like 192.0.2.10"
            }
        }
    }

    public func validate() throws {
        let s = Array(ssid.utf8), p = Array(password.utf8)
        if s.isEmpty || s.count > 32 || s.contains(0) { throw Problem.ssid }
        if p.count > 64 || (1...7).contains(p.count) || p.contains(0) { throw Problem.password }
        if key.count != 32 || key.allSatisfy({ $0 == 0 }) { throw Problem.key }
        if hints.count > 4 || hints.contains(where: { WirelessJoin.ipv4($0) == nil }) { throw Problem.hints }
    }

    public func payload() throws -> [UInt8] {
        try validate()
        let s = Array(ssid.utf8), p = Array(password.utf8)
        var out = [UInt8(s.count)] + s + [UInt8(p.count)] + p + key
        out += [UInt8(port & 0xFF), UInt8(port >> 8), UInt8(hints.count)]
        for h in hints { out += WirelessJoin.ipv4(h)! }
        return out
    }

    /// Parses a NET_JOIN payload (the stand-in board's side); nil for
    /// anything the firmware would refuse (`gn_parse_join`).
    public init?(payload p: [UInt8]) {
        var r = ByteReader(p)
        guard let sl = r.u8(), let s = r.take(Int(sl)), let pl = r.u8(), let pw = r.take(Int(pl)), let key = r.take(32),
              let port = r.u16(), let n = r.u8(), n <= 4, let raw = r.take(Int(n) * 4) else { return nil }
        let hints = stride(from: 0, to: raw.count, by: 4).map { raw[$0..<($0 + 4)].map(String.init).joined(separator: ".") }
        guard let ssid = String(bytes: s, encoding: .utf8), let password = String(bytes: pw, encoding: .utf8), port != 0 else { return nil }
        self.init(ssid: ssid, password: password, key: key, port: port, hints: hints)
        guard (try? validate()) != nil else { return nil }
    }

    /// "a.b.c.d" to four bytes.
    public static func ipv4(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let bytes = parts.compactMap { UInt8($0) }
        return bytes.count == 4 ? bytes : nil
    }
}
