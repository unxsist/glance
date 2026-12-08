#if os(Linux)
import COpenSSL
import Foundation
import Glibc

/// An OpenSSL connection on a non-blocking socket, so every step has a
/// deadline. Used for the connection to a printer, and by the tests for the
/// other end of one.
final class OpenSSLPipe: ByteStream {
    private let fd: Int32
    private(set) var ssl: OpaquePointer?
    private var closed = false

    /// Once per process, before any other OpenSSL call.
    static let prepare: Void = {
        glance_ssl_init()
        // A write to a connection the peer closed must be an error, not a signal.
        signal(SIGPIPE, SIG_IGN)
    }()

    /// Takes over the connected socket `fd`, which it closes when done.
    init(fd: Int32, context: OpaquePointer) throws {
        self.fd = fd
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        guard let s = SSL_new(context) else {
            // Marked first, so the socket is closed once whether or not
            // `deinit` runs for an object whose `init` threw.
            closed = true
            Glibc.close(fd)
            throw StreamError.handshake(OpenSSLPipe.lastError())
        }
        ssl = s
        SSL_set_fd(s, fd)
    }

    deinit { close() }

    /// Runs the handshake: `step` is `SSL_connect` or `SSL_accept`.
    func handshake(timeout: Double, _ step: (OpaquePointer) -> Int32) throws {
        guard let ssl else { throw StreamError.closed }
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            ERR_clear_error()
            let r = step(ssl)
            if r == 1 { return }
            switch SSL_get_error(ssl, r) {
            case SSL_ERROR_WANT_READ: try wait(POLLIN, until: deadline, StreamError.handshake("no answer to the TLS hello"))
            case SSL_ERROR_WANT_WRITE: try wait(POLLOUT, until: deadline, StreamError.handshake("no answer to the TLS hello"))
            default: throw StreamError.handshake(OpenSSLPipe.lastError())
            }
        }
    }

    /// The fingerprint of the certificate the other side showed.
    func peerFingerprint() throws -> String {
        guard let ssl, let certificate = glance_ssl_peer_certificate(ssl) else { throw StreamError.handshake("the server sent no certificate") }
        defer { X509_free(certificate) }
        var der: UnsafeMutablePointer<UInt8>?
        let length = i2d_X509(certificate, &der)
        guard length > 0, let der else { throw StreamError.handshake("the server's certificate could not be read") }
        defer { CRYPTO_free(der, "OpenSSLStream.swift", 0) }
        return TLS.fingerprint(ofCertificate: Array(UnsafeBufferPointer(start: der, count: Int(length))))
    }

    func read(max: Int, timeout: Double) throws -> [UInt8] {
        guard let ssl else { throw StreamError.closed }
        var buffer = [UInt8](repeating: 0, count: Swift.max(1, max))
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            ERR_clear_error()
            let n = SSL_read(ssl, &buffer, Int32(buffer.count))
            if n > 0 { return Array(buffer[0..<Int(n)]) }
            switch SSL_get_error(ssl, n) {
            case SSL_ERROR_WANT_READ:
                if !poll(POLLIN, until: deadline) { return [] }
            case SSL_ERROR_WANT_WRITE:
                if !poll(POLLOUT, until: deadline) { return [] }
            case SSL_ERROR_ZERO_RETURN:
                throw StreamError.closed
            case SSL_ERROR_SYSCALL:
                // The peer went away without a TLS goodbye.
                throw StreamError.closed
            default:
                throw StreamError.failed(OpenSSLPipe.lastError())
            }
        }
    }

    func write(_ bytes: [UInt8], timeout: Double) throws {
        guard let ssl else { throw StreamError.closed }
        let deadline = Date().addingTimeInterval(timeout)
        var sent = 0
        while sent < bytes.count {
            ERR_clear_error()
            let n = bytes[sent...].withUnsafeBytes { SSL_write(ssl, $0.baseAddress, Int32($0.count)) }
            if n > 0 {
                sent += Int(n)
                continue
            }
            switch SSL_get_error(ssl, n) {
            case SSL_ERROR_WANT_WRITE: try wait(POLLOUT, until: deadline, StreamError.timedOut)
            case SSL_ERROR_WANT_READ: try wait(POLLIN, until: deadline, StreamError.timedOut)
            case SSL_ERROR_ZERO_RETURN, SSL_ERROR_SYSCALL: throw StreamError.closed
            default: throw StreamError.failed(OpenSSLPipe.lastError())
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let ssl {
            // One try at a goodbye; the socket does not block.
            _ = SSL_shutdown(ssl)
            SSL_free(ssl)
            self.ssl = nil
        }
        Glibc.close(fd)
    }

    // MARK: Waiting

    /// Waits for the socket; false when the deadline passes first.
    private func poll(_ events: Int32, until deadline: Date) -> Bool {
        let left = deadline.timeIntervalSinceNow
        guard left > 0 else { return false }
        var p = pollfd(fd: fd, events: Int16(events), revents: 0)
        return Glibc.poll(&p, 1, Int32(min(left, 3600) * 1000) + 1) > 0
    }

    private func wait(_ events: Int32, until deadline: Date, _ error: StreamError) throws {
        if !poll(events, until: deadline) { throw error }
    }

    /// What OpenSSL has to say about the last failure on this thread.
    static func lastError() -> String {
        var parts: [String] = []
        while true {
            let code = ERR_get_error()
            if code == 0 { break }
            var buffer = [CChar](repeating: 0, count: 256)
            ERR_error_string_n(code, &buffer, buffer.count)
            parts.append(String(cString: buffer))
        }
        return parts.isEmpty ? "the connection broke during the handshake" : parts.joined(separator: "; ")
    }
}

/// TLS to a printer through the system's OpenSSL.
final class OpenSSLStream: SecureStream {
    private let pipe: OpenSSLPipe
    private(set) var peerFingerprint = ""

    init(_ target: TLSTarget) throws {
        _ = OpenSSLPipe.prepare
        let fd = try OpenSSLStream.connect(host: target.host, port: target.port, timeout: target.connectTimeout)
        guard let context = SSL_CTX_new(TLS_client_method()) else {
            Glibc.close(fd)
            throw StreamError.handshake(OpenSSLPipe.lastError())
        }
        // The connection keeps its own reference to the settings.
        defer { SSL_CTX_free(context) }
        _ = glance_ssl_ctx_min_tls12(context)
        if target.capAtTLS12 { _ = glance_ssl_ctx_max_tls12(context) }
        // No authority is consulted: the certificate is compared with the
        // remembered one below, before any data is sent.
        SSL_CTX_set_verify(context, SSL_VERIFY_NONE, nil)
        pipe = try OpenSSLPipe(fd: fd, context: context)
        do {
            if let name = target.serverName, !name.isEmpty, let ssl = pipe.ssl { _ = glance_ssl_set_server_name(ssl, name) }
            try pipe.handshake(timeout: target.connectTimeout) { SSL_connect($0) }
            peerFingerprint = try pipe.peerFingerprint()
            if let pin = target.pin, !TLS.sameFingerprint(pin, peerFingerprint) {
                throw StreamError.certificateChanged(expected: pin, found: peerFingerprint)
            }
        } catch {
            pipe.close()
            throw error
        }
    }

    func read(max: Int, timeout: Double) throws -> [UInt8] { try pipe.read(max: max, timeout: timeout) }

    func write(_ bytes: [UInt8], timeout: Double) throws { try pipe.write(bytes, timeout: timeout) }

    func close() { pipe.close() }

    /// A connected TCP socket, or `unreachable`.
    static func connect(host: String, port: Int, timeout: Double) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &list)
        guard status == 0, let first = list else {
            throw StreamError.unreachable("no address for \(host): " + String(cString: gai_strerror(status)))
        }
        defer { freeaddrinfo(list) }
        var why = "no address worked"
        var next: UnsafeMutablePointer<addrinfo>? = first
        let deadline = Date().addingTimeInterval(timeout)
        while let info = next {
            next = info.pointee.ai_next
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
            var one: Int32 = 1
            setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            if Glibc.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return fd }
            if errno == EINPROGRESS {
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let left = max(0, deadline.timeIntervalSinceNow)
                if Glibc.poll(&p, 1, Int32(left * 1000) + 1) > 0 {
                    var error: Int32 = 0
                    var size = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size)
                    if error == 0 { return fd }
                    why = String(cString: strerror(error))
                } else {
                    why = "no answer in \(Int(timeout)) s"
                }
            } else {
                why = String(cString: strerror(errno))
            }
            Glibc.close(fd)
        }
        throw StreamError.unreachable(why)
    }
}
#endif
