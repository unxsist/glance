import Foundation

@testable import GlancePrinters

#if os(Linux)
import COpenSSL
import Glibc
#else
import Network
import Security
#endif

/// The printer's end of the TLS connection, for the tests: listens on a
/// free port of this computer only, shows the test certificate, and hands
/// every connection whose handshake completed to `serve` on a thread of its
/// own. Built on the platform's TLS, like the client: OpenSSL on Linux,
/// Network.framework on macOS.
final class TestTLSServer: @unchecked Sendable {
    let port: Int
    private let lock = NSLock()
    private var stopped = false
    private var tcpConnections = 0
    private var completedHandshakes = 0

    /// TCP connections accepted, whether or not the handshake completed.
    var accepted: Int {
        lock.lock()
        defer { lock.unlock() }
        return tcpConnections
    }

    /// Connections that got through the TLS handshake.
    var handshakes: Int {
        lock.lock()
        defer { lock.unlock() }
        return completedHandshakes
    }

    private func count(handshake: Bool) {
        lock.lock()
        if handshake { completedHandshakes += 1 } else { tcpConnections += 1 }
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    #if os(Linux)
    private let listening: Int32
    private let context: OpaquePointer

    init(certificate: TestCertificate, serve: @escaping @Sendable (ByteStream) -> Void) throws {
        _ = OpenSSLPipe.prepare
        guard let context = SSL_CTX_new(TLS_server_method()) else { throw TestCertificate.Failure(description: OpenSSLPipe.lastError()) }
        // 1 is SSL_FILETYPE_PEM, a macro Swift does not import.
        guard SSL_CTX_use_certificate_file(context, certificate.certificate.path, 1) == 1,
              SSL_CTX_use_PrivateKey_file(context, certificate.key.path, 1) == 1 else {
            throw TestCertificate.Failure(description: "the test certificate could not be loaded: " + OpenSSLPipe.lastError())
        }
        self.context = context
        let socket = try TestSockets.listenOnLoopback()
        listening = socket.fd
        port = socket.port

        let thread = Thread { [self] in
            while !isStopped {
                var p = pollfd(fd: listening, events: Int16(POLLIN), revents: 0)
                guard poll(&p, 1, 50) > 0 else { continue }
                let fd = accept(listening, nil, nil)
                guard fd >= 0 else { continue }
                // A printer that is off answers nothing, not a handshake.
                guard !isStopped else {
                    close(fd)
                    break
                }
                count(handshake: false)
                Thread { [self] in
                    guard let pipe = try? OpenSSLPipe(fd: fd, context: self.context) else { return }
                    defer { pipe.close() }
                    guard (try? pipe.handshake(timeout: 5) { SSL_accept($0) }) != nil else { return }
                    count(handshake: true)
                    serve(pipe)
                }.start()
            }
            close(listening)
        }
        thread.name = "test.tls.accept"
        thread.start()
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
    #else
    private let listener: NWListener

    init(certificate: TestCertificate, serve: @escaping @Sendable (ByteStream) -> Void) throws {
        let tls = NWProtocolTLS.Options()
        guard let identity = sec_identity_create(try certificate.identity()) else {
            throw TestCertificate.Failure(description: "the test identity was not accepted by the Security framework")
        }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: .any)
        self.listener = listener

        let ready = DispatchSemaphore(value: 0)
        let trouble = Trouble()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                ready.signal()
            case .failed(let error):
                trouble.words = "\(error)"
                ready.signal()
            default:
                break
            }
        }
        // `self` is not complete yet: the handler reaches it through a box
        // filled in below.
        let me = Weak()
        listener.newConnectionHandler = { connection in
            guard let server = me.server, !server.isStopped else {
                connection.cancel()
                return
            }
            server.count(handshake: false)
            Thread {
                let pipe = NetworkPipe(connection)
                defer { pipe.close() }
                // Ready means the handshake is done; a client that walks
                // away from the certificate never gets there.
                guard (try? pipe.open(on: DispatchQueue(label: "test.tls.connection"), timeout: 5)) != nil else { return }
                server.count(handshake: true)
                serve(pipe)
            }.start()
        }
        listener.start(queue: DispatchQueue(label: "test.tls.listener"))
        guard ready.wait(timeout: .now() + 5) == .success, trouble.words == nil, let bound = listener.port else {
            listener.cancel()
            throw TestCertificate.Failure(description: "the test listener did not start: " + (trouble.words ?? "no port in 5 s"))
        }
        port = Int(bound.rawValue)
        me.server = self
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        listener.cancel()
    }

    private final class Trouble: @unchecked Sendable {
        var words: String?
    }

    private final class Weak: @unchecked Sendable {
        weak var server: TestTLSServer?
    }
    #endif
}

#if os(Linux)
/// Plain socket calls, kept out of the test cases (inside one, `bind` means
/// something else on macOS).
enum TestSockets {
    /// A listening TCP socket on a free port of 127.0.0.1.
    static func listenOnLoopback() throws -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw TestCertificate.Failure(description: "no socket") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw TestCertificate.Failure(description: "could not listen on 127.0.0.1")
        }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) }
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }
}
#endif
