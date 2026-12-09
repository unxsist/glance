#if os(Windows)
import CGlanceWin
import Foundation
import GlanceCore
import WinSDK

/// TLS to a printer through Windows' own TLS (SChannel, through SSPI; the C
/// side is `CGlanceWin/tls.c`). The same rules as on Linux and macOS: TLS 1.2
/// at least (and at most when the target says so), no authority consulted,
/// and the certificate's fingerprint checked against the pin before
/// anything is sent.
final class SChannelStream: SecureStream {
    private var tls: OpaquePointer?
    private let lock = NSLock()
    private(set) var peerFingerprint = ""

    init(_ target: TLSTarget) throws {
        let socket = try SChannelStream.connect(host: target.host, port: target.port, timeout: target.connectTimeout)
        var result: Int32 = 0
        var error = [CChar](repeating: 0, count: 512)
        let name = (target.serverName ?? "").utf16.map { UInt16($0) } + [0]
        let handle = name.withUnsafeBufferPointer { serverName in
            glance_tls_connect(UInt64(socket), serverName.baseAddress, target.capAtTLS12 ? 0 : 1,
                               SChannelStream.milliseconds(target.connectTimeout), &result, &error, Int32(error.count))
        }
        guard let handle else {
            let why = String(cString: error)
            switch Int(result) {
            case GLANCE_TLS_TIMEOUT: throw StreamError.handshake(why.isEmpty ? "no answer to the TLS hello" : why)
            case GLANCE_TLS_CLOSED: throw StreamError.handshake(why.isEmpty ? "the connection broke during the handshake" : why)
            default: throw StreamError.handshake(why.isEmpty ? "the handshake failed" : why)
            }
        }
        tls = handle
        do {
            peerFingerprint = try SChannelStream.fingerprint(handle)
            if let pin = target.pin, !TLS.sameFingerprint(pin, peerFingerprint) {
                throw StreamError.certificateChanged(expected: pin, found: peerFingerprint)
            }
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    /// The TLS version the handshake settled on: 12, 13, or 0 when unknown.
    var version: Int {
        lock.lock()
        defer { lock.unlock() }
        guard let tls else { return 0 }
        return Int(glance_tls_version(tls))
    }

    func read(max: Int, timeout: Double) throws -> [UInt8] {
        guard let tls = handle() else { throw StreamError.closed }
        var buffer = [UInt8](repeating: 0, count: Swift.max(1, max))
        let n = glance_tls_read(tls, &buffer, Int32(buffer.count), SChannelStream.milliseconds(timeout))
        if n > 0 { return Array(buffer[0..<Int(n)]) }
        if n == 0 { return [] }
        throw failure(-n, tls)
    }

    func write(_ bytes: [UInt8], timeout: Double) throws {
        guard let tls = handle() else { throw StreamError.closed }
        guard !bytes.isEmpty else { return }
        let r = bytes.withUnsafeBufferPointer { glance_tls_write(tls, $0.baseAddress, Int32($0.count), SChannelStream.milliseconds(timeout)) }
        if r != Int32(GLANCE_TLS_OK) { throw failure(r, tls) }
    }

    func close() {
        lock.lock()
        let handle = tls
        tls = nil
        lock.unlock()
        if let handle { glance_tls_close(handle) }
    }

    private func handle() -> OpaquePointer? {
        lock.lock()
        defer { lock.unlock() }
        return tls
    }

    private func failure(_ result: Int32, _ tls: OpaquePointer) -> StreamError {
        switch Int(result) {
        case GLANCE_TLS_TIMEOUT: return .timedOut
        case GLANCE_TLS_CLOSED: return .closed
        default:
            let words = glance_tls_last_error(tls).map { String(cString: $0) } ?? ""
            return .failed(words.isEmpty ? "the TLS connection failed" : words)
        }
    }

    private static func fingerprint(_ tls: OpaquePointer) throws -> String {
        let needed = glance_tls_peer_certificate(tls, nil, 0)
        guard needed != 0 else { throw StreamError.handshake("the server sent no certificate") }
        var der = [UInt8](repeating: 0, count: Int(abs(needed)))
        let length = glance_tls_peer_certificate(tls, &der, Int32(der.count))
        guard length > 0 else { throw StreamError.handshake("the server's certificate could not be read") }
        return TLS.fingerprint(ofCertificate: Array(der[0..<Int(length)]))
    }

    static func milliseconds(_ seconds: Double) -> Int32 {
        Int32(max(1, min(seconds * 1000, Double(Int32.max / 2))))
    }

    /// A connected TCP socket, or `unreachable`.
    static func connect(host: String, port: Int, timeout: Double) throws -> SOCKET {
        WinSock.start()
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = Int32(SOCK_STREAM)
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &list)
        guard status == 0, let first = list else {
            throw StreamError.unreachable("no address for \(host): " + WinSock.errorText(status == 0 ? Int32(WSAHOST_NOT_FOUND) : status))
        }
        defer { freeaddrinfo(list) }
        var why = "no address worked"
        var next: UnsafeMutablePointer<addrinfo>? = first
        let deadline = Date().addingTimeInterval(timeout)
        while let info = next {
            next = info.pointee.ai_next
            let s = WinSDK.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard s != INVALID_SOCKET else { continue }
            let left = max(0.05, deadline.timeIntervalSinceNow)
            let code = WinSock.connect(s, info.pointee.ai_addr, Int32(info.pointee.ai_addrlen), timeout: left)
            if code == 0 { return s }
            why = code == Int32(WSAETIMEDOUT) ? "no answer in \(Int(timeout)) s" : WinSock.errorText(code)
            closesocket(s)
        }
        throw StreamError.unreachable(why)
    }
}
#endif
