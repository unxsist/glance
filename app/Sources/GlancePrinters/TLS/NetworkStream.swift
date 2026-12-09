#if canImport(Network) && !os(Linux)
import Foundation
import Network
import Security

/// A Network.framework connection behind blocking calls with deadlines:
/// the framework's callbacks fill a buffer, and `read` waits on it.
/// Used for the connection to a printer, and by the tests for the other
/// end of one.
final class NetworkPipe: ByteStream {
    private let connection: NWConnection
    private let state = State()

    /// What the framework's callbacks and the reading thread share.
    private final class State: @unchecked Sendable {
        let condition = NSCondition()
        // All under `condition`.
        var buffer: [UInt8] = []
        var ended = false
        var closed = false
        var outcome: Outcome?

        /// The first outcome counts; later state changes do not rewrite it.
        func settle(_ new: Outcome) {
            condition.lock()
            if outcome == nil { outcome = new }
            condition.broadcast()
            condition.unlock()
        }

        func end() {
            condition.lock()
            ended = true
            condition.broadcast()
            condition.unlock()
        }
    }

    private enum Outcome {
        case ready
        /// With the framework's words, and whether TLS was what failed.
        case failed(String, tls: Bool)

        static func failure(_ error: NWError) -> Outcome {
            if case .tls = error { return .failed("\(error)", tls: true) }
            return .failed("\(error)", tls: false)
        }
    }

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    deinit { connection.cancel() }

    /// Starts the connection and waits until it is ready to carry data
    /// (for TLS: until the handshake is done).
    /// - Throws: `StreamError.handshake` when TLS failed, `StreamError.failed`
    ///   for anything else (both with the framework's words), or
    ///   `StreamError.timedOut`.
    func open(on queue: DispatchQueue, timeout: Double) throws {
        let state = self.state
        connection.stateUpdateHandler = { [weak connection] new in
            switch new {
            case .ready:
                state.settle(.ready)
                if let connection { NetworkPipe.pump(connection, into: state) }
            case .failed(let error):
                state.settle(.failure(error))
                state.end()
            case .waiting(let error):
                // No route or refused: the framework would wait for the
                // network to change; a printer link retries by itself.
                state.settle(.failure(error))
            case .cancelled:
                state.settle(.failed("cancelled", tls: false))
                state.end()
            default:
                break
            }
        }
        connection.start(queue: queue)

        state.condition.lock()
        let deadline = Date().addingTimeInterval(timeout)
        while state.outcome == nil, state.condition.wait(until: deadline) {}
        let outcome = state.outcome
        state.condition.unlock()
        switch outcome {
        case .ready?:
            return
        case .failed(let why, let tls)?:
            connection.cancel()
            throw tls ? StreamError.handshake(why) : StreamError.failed(why)
        case nil:
            connection.cancel()
            throw StreamError.timedOut
        }
    }

    /// Keeps one receive outstanding and appends what arrives.
    private static func pump(_ connection: NWConnection, into state: State) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak connection] data, _, complete, error in
            state.condition.lock()
            if let data, !data.isEmpty { state.buffer.append(contentsOf: data) }
            if complete || error != nil { state.ended = true }
            let more = !state.ended
            state.condition.broadcast()
            state.condition.unlock()
            if more, let connection { pump(connection, into: state) }
        }
    }

    func read(max: Int, timeout: Double) throws -> [UInt8] {
        state.condition.lock()
        defer { state.condition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while state.buffer.isEmpty, !state.ended, !state.closed, state.condition.wait(until: deadline) {}
        if !state.buffer.isEmpty {
            let count = min(Swift.max(1, max), state.buffer.count)
            let out = Array(state.buffer[0..<count])
            state.buffer.removeFirst(count)
            return out
        }
        if state.ended || state.closed { throw StreamError.closed }
        return []
    }

    func write(_ bytes: [UInt8], timeout: Double) throws {
        state.condition.lock()
        let gone = state.ended || state.closed
        state.condition.unlock()
        if gone { throw StreamError.closed }
        let done = DispatchSemaphore(value: 0)
        let result = Box()
        connection.send(content: Data(bytes), completion: .contentProcessed { error in
            result.error = error.map { "\($0)" }
            done.signal()
        })
        if done.wait(timeout: .now() + timeout) == .timedOut { throw StreamError.timedOut }
        if let error = result.error { throw StreamError.failed(error) }
    }

    func close() {
        state.condition.lock()
        state.closed = true
        state.condition.broadcast()
        state.condition.unlock()
        connection.cancel()
    }

    private final class Box: @unchecked Sendable {
        var error: String?
    }
}

/// TLS to a printer through Network.framework.
final class NetworkStream: SecureStream {
    private let pipe: NetworkPipe
    private let seen: Seen

    /// What the certificate check found, written on the connection's queue.
    private final class Seen: @unchecked Sendable {
        let lock = NSLock()
        var fingerprint = ""
        var mismatch = false
    }

    var peerFingerprint: String {
        seen.lock.lock()
        defer { seen.lock.unlock() }
        return seen.fingerprint
    }

    init(_ target: TLSTarget) throws {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: target.port)) else {
            throw StreamError.unreachable("port \(target.port) is not a port")
        }
        let seen = Seen()
        self.seen = seen
        let queue = DispatchQueue(label: "glance.printer.tls")
        let tls = NWProtocolTLS.Options()
        let security = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        if target.capAtTLS12 { sec_protocol_options_set_max_tls_protocol_version(security, .TLSv12) }
        if let name = target.serverName, !name.isEmpty { sec_protocol_options_set_tls_server_name(security, name) }
        // A resumed session skips the certificate check below: the framework
        // trusts what it checked last time. Every connection must show its
        // certificate, so sessions are not resumed.
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        // No authority is consulted: the certificate is compared with the
        // remembered one, and the handshake fails when it differs, so
        // nothing is sent to a stranger. Set before the connection is
        // made: the connection takes a copy of these options.
        let pin = target.pin
        sec_protocol_options_set_verify_block(security, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            guard let leaf = chain?.first else {
                complete(false)
                return
            }
            let fingerprint = TLS.fingerprint(ofCertificate: [UInt8](SecCertificateCopyData(leaf) as Data))
            let accepted = pin.map { TLS.sameFingerprint($0, fingerprint) } ?? true
            seen.lock.lock()
            seen.fingerprint = fingerprint
            seen.mismatch = !accepted
            seen.lock.unlock()
            complete(accepted)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = max(1, Int(target.connectTimeout.rounded(.up)))
        pipe = NetworkPipe(NWConnection(host: NWEndpoint.Host(target.host), port: port, using: NWParameters(tls: tls, tcp: tcp)))
        do {
            try pipe.open(on: queue, timeout: target.connectTimeout + 1)
        } catch {
            seen.lock.lock()
            let wrong = seen.mismatch, found = seen.fingerprint
            seen.lock.unlock()
            if wrong, let pin { throw StreamError.certificateChanged(expected: pin, found: found) }
            switch error {
            case StreamError.handshake:
                throw error
            case StreamError.failed(let why):
                // Before the certificate was seen it is the network; after, the handshake.
                throw found.isEmpty ? StreamError.unreachable(why) : StreamError.handshake(why)
            default:
                throw StreamError.unreachable("no answer in \(Int(target.connectTimeout)) s")
            }
        }
        // Connected without the check having run: do not go on unchecked.
        if peerFingerprint.isEmpty {
            pipe.close()
            throw StreamError.handshake("the certificate was not shown")
        }
    }

    func read(max: Int, timeout: Double) throws -> [UInt8] { try pipe.read(max: max, timeout: timeout) }

    func write(_ bytes: [UInt8], timeout: Double) throws { try pipe.write(bytes, timeout: timeout) }

    func close() { pipe.close() }
}
#endif
