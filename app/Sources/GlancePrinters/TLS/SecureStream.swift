import Foundation
import GlanceControl

/// Bytes both ways with deadlines: what the MQTT session talks through.
/// One thread reads and writes; nothing here is called from two at once.
public protocol ByteStream: AnyObject {
    /// Up to `max` bytes. Waits at most `timeout` seconds and returns an
    /// empty array when nothing came. Throws `StreamError.closed` when the
    /// other side has closed.
    func read(max: Int, timeout: Double) throws -> [UInt8]
    /// Writes all of `bytes` or throws.
    func write(_ bytes: [UInt8], timeout: Double) throws
    func close()
}

/// A TLS connection whose peer has been identified by its certificate.
public protocol SecureStream: ByteStream {
    /// `sha256:` and the hex SHA-256 of the peer's certificate (DER).
    var peerFingerprint: String { get }
}

public enum StreamError: Error, Equatable, CustomStringConvertible {
    /// No TCP connection: refused, no route, no answer in time.
    case unreachable(String)
    /// The TLS handshake failed, with the library's words.
    case handshake(String)
    /// The peer's certificate is not the remembered one. Nothing was sent
    /// to it beyond the handshake.
    case certificateChanged(expected: String, found: String)
    case closed
    case timedOut
    case failed(String)
    /// No TLS on this platform yet.
    case unsupported

    public var description: String {
        switch self {
        case .unreachable(let why): return "cannot reach it: \(why)"
        case .handshake(let why): return "TLS handshake failed: \(why)"
        case .certificateChanged(let expected, let found): return "the certificate changed: expected \(expected), found \(found)"
        case .closed: return "the other side closed the connection"
        case .timedOut: return "timed out"
        case .failed(let why): return why
        case .unsupported: return "TLS is not available on this platform"
        }
    }
}

/// How to reach a TLS server whose certificate no public authority vouches
/// for (a printer's is issued by its maker's own authority and names the
/// serial number, not the address). Trust is the certificate itself: its
/// fingerprint is remembered once, at setup, and required ever after.
public struct TLSTarget: Equatable, Sendable {
    public var host: String
    public var port: Int
    /// Sent as the TLS server name, when the server wants one.
    public var serverName: String?
    /// The remembered fingerprint (`sha256:…`). Nil accepts any
    /// certificate and reports its fingerprint: for the one connection at
    /// setup where the user is shown the fingerprint, never afterwards.
    public var pin: String?
    public var connectTimeout = 8.0
    /// Some printer firmware never answers a TLS 1.3 hello.
    public var capAtTLS12 = true

    public init(host: String, port: Int, serverName: String? = nil, pin: String? = nil) {
        self.host = host
        self.port = port
        self.serverName = serverName
        self.pin = pin
    }
}

public enum TLS {
    /// Connects, completes the handshake and checks the pin. The platform's
    /// own TLS does the work: OpenSSL on Linux, Network.framework on macOS,
    /// SChannel on Windows.
    public static func connect(_ target: TLSTarget) throws -> SecureStream {
        #if os(Linux)
        return try OpenSSLStream(target)
        #elseif os(Windows)
        return try SChannelStream(target)
        #elseif canImport(Network)
        return try NetworkStream(target)
        #else
        throw StreamError.unsupported
        #endif
    }

    /// `sha256:` and the lowercase hex SHA-256 of a certificate's DER bytes.
    public static func fingerprint(ofCertificate der: [UInt8]) -> String {
        "sha256:" + SHA256.digest(Data(der)).map { String(format: "%02x", $0) }.joined()
    }

    /// Fingerprints compare without case, spaces or colons between bytes,
    /// with or without the `sha256:` prefix.
    public static func sameFingerprint(_ a: String, _ b: String) -> Bool {
        func bare(_ s: String) -> String {
            var t = s.lowercased()
            if t.hasPrefix("sha256:") { t.removeFirst(7) }
            return t.filter { $0.isHexDigit }
        }
        let x = bare(a), y = bare(b)
        return x.count == 64 && x == y
    }
}
