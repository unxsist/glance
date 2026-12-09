import Foundation
import XCTest

@testable import GlancePrinters

#if os(Linux)
import COpenSSL
#elseif os(Windows)
import GlanceCore
import WinSDK
#else
import Network
import Security
#endif

#if os(Windows)
/// The printer's end of the TLS connection on Windows. Windows' own TLS
/// cannot be a server with a key made on the spot (SChannel wants it in a
/// certificate store), so the TLS end is Node's (OpenSSL inside), in front
/// of a plain socket of the test: Node finishes the handshake, then relays
/// the bytes both ways and passes on a hang-up. It reports each TCP
/// connection and each finished handshake, so the counts mean what they
/// mean on the other systems. Skips the test when Node is not installed.
final class TestTLSServer: @unchecked Sendable {
    let port: Int
    private let state = State()
    private let node: Process
    private let input = Pipe()

    var accepted: Int { state.locked { $0.tcp } }
    var handshakes: Int { state.locked { $0.tls } }

    /// What the reader and accepting threads share with the server.
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        var tcp = 0, tls = 0, stopped = false
        func locked<T>(_ body: (State) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(self)
        }
    }

    static let script = """
        const tls = require('tls'), net = require('net'), fs = require('fs');
        const [cert, key, backend] = process.argv.slice(2);
        const say = (line) => process.stdout.write(line + '\\n');
        const server = tls.createServer({ cert: fs.readFileSync(cert), key: fs.readFileSync(key), minVersion: 'TLSv1.2' }, (secure) => {
          say('tls');
          const plain = net.connect(Number(backend), '127.0.0.1');
          secure.pipe(plain);
          plain.pipe(secure);
          plain.on('error', () => secure.destroy());
          secure.on('error', () => plain.destroy());
        });
        server.on('connection', () => say('tcp'));
        server.on('tlsClientError', () => {});
        server.listen(0, '127.0.0.1', () => say('port ' + server.address().port));
        process.stdin.on('end', () => process.exit(0));
        process.stdin.resume();
        """

    static func nodePath() -> String? {
        if let found = HostSearchPathForTests.find("node.exe") { return found }
        let standard = "C:\\Program Files\\nodejs\\node.exe"
        return FileManager.default.fileExists(atPath: standard) ? standard : nil
    }

    init(certificate: TestCertificate, serve: @escaping @Sendable (ByteStream) -> Void) throws {
        guard let nodePath = TestTLSServer.nodePath() else {
            throw XCTSkip("the Windows TLS tests need Node.js for the printer's end of the connection")
        }
        let (listening, backendPort) = try TestSockets.listenOnLoopback()
        let state = self.state
        let scriptFile = certificate.folder.appendingPathComponent("tls-peer.js")
        try TestTLSServer.script.write(to: scriptFile, atomically: true, encoding: .utf8)
        node = Process()
        node.executableURL = URL(fileURLWithPath: nodePath)
        node.arguments = [scriptFile.path, certificate.certificate.path, certificate.key.path, String(backendPort)]
        let output = Pipe()
        node.standardOutput = output
        node.standardError = FileHandle.nullDevice
        node.standardInput = input
        try node.run()

        let portFound = DispatchSemaphore(value: 0)
        let reported = Box()
        let reader = Thread {
            let handle = output.fileHandleForReading
            var pending = ""
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                pending += String(decoding: data, as: UTF8.self)
                while let newline = pending.firstIndex(of: "\n") {
                    let line = pending[..<newline].trimmingCharacters(in: .whitespacesAndNewlines)
                    pending = String(pending[pending.index(after: newline)...])
                    if line.hasPrefix("port "), let p = Int(line.dropFirst(5)) {
                        reported.port = p
                        portFound.signal()
                    } else if line == "tcp" {
                        state.locked { $0.tcp += 1 }
                    } else if line == "tls" {
                        state.locked { $0.tls += 1 }
                    }
                }
            }
        }
        reader.start()
        guard portFound.wait(timeout: .now() + 15) == .success, let p = reported.port else {
            node.terminate()
            closesocket(listening)
            throw TestCertificate.Failure(description: "the Node TLS peer did not start")
        }
        port = p

        let accepting = Thread {
            while !state.locked({ $0.stopped }) {
                guard TestSockets.readable(listening, milliseconds: 50) else { continue }
                let client = accept(listening, nil, nil)
                guard client != INVALID_SOCKET else { continue }
                Thread {
                    let stream = TestSockets.PlainStream(client)
                    serve(stream)
                    stream.close()
                }.start()
            }
            closesocket(listening)
        }
        accepting.start()
    }

    func stop() {
        let was = state.locked { s -> Bool in
            defer { s.stopped = true }
            return s.stopped
        }
        guard !was else { return }
        try? input.fileHandleForWriting.close()
        node.terminate()
        node.waitUntilExit()
    }

    deinit { stop() }

    private final class Box: @unchecked Sendable {
        var port: Int?
    }
}

/// `PATH` lookup for the tests (the engine's own needs GlanceScreens).
enum HostSearchPathForTests {
    static func find(_ program: String) -> String? {
        let path = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        for dir in path.split(separator: ";") where !dir.isEmpty {
            let candidate = String(dir) + "\\" + program
            if FileManager.default.fileExists(atPath: candidate) { return candidate }
        }
        return nil
    }
}
#endif

#if !os(Windows)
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
#endif
