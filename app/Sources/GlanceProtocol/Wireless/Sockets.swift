import Foundation
import GlanceCore

#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
private let SOCK_STREAM_ = Int32(SOCK_STREAM.rawValue)
private let SOCK_DGRAM_ = Int32(SOCK_DGRAM.rawValue)
private let SEND_FLAGS = Int32(MSG_NOSIGNAL)
#elseif canImport(Darwin)
import Darwin
private let SOCK_STREAM_ = SOCK_STREAM
private let SOCK_DGRAM_ = SOCK_DGRAM
private let SEND_FLAGS: Int32 = 0
#endif

// Plain BSD sockets for the wireless link: Foundation has no portable
// socket API on Linux, and Glance takes no packages. IPv4 only, like the
// boards.

public enum SocketError: Error, CustomStringConvertible {
    case system(String, Int32)
    case badAddress(String)
    case timedOut

    public var description: String {
        switch self {
        #if os(Windows)
        case .system(let call, let e): return "\(call): \(WinSock.errorText(e))"
        #else
        case .system(let call, let e): return "\(call): \(String(cString: strerror(e)))"
        #endif
        case .badAddress(let a): return "not an IPv4 address: \(a)"
        case .timedOut: return "timed out"
        }
    }
}

/// An IPv4 address and port.
public struct SocketAddress: Hashable, Sendable, CustomStringConvertible {
    /// a.b.c.d as (a << 24) | (b << 16) | (c << 8) | d.
    public var ip: UInt32
    public var port: UInt16

    public init(ip: UInt32, port: UInt16) {
        self.ip = ip
        self.port = port
    }

    public init?(_ text: String, port: UInt16) {
        guard let b = WirelessJoin.ipv4(text) else { return nil }
        self.init(ip: UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]), port: port)
    }

    public static let broadcast = UInt32.max

    public var host: String { "\(ip >> 24).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)" }
    public var description: String { "\(host):\(port)" }

    #if !os(Windows)
    var sockaddr: sockaddr_in {
        var a = sockaddr_in()
        #if canImport(Darwin)
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = ip.bigEndian
        return a
    }

    init(_ a: sockaddr_in) {
        ip = UInt32(bigEndian: a.sin_addr.s_addr)
        port = UInt16(bigEndian: a.sin_port)
    }
    #endif
}

// Windows: SocketsWindows.swift.
#if !os(Windows)

enum Sock {
    static func check(_ result: Int32, _ call: String) throws {
        if result < 0 { throw SocketError.system(call, errno) }
    }

    static func closeDescriptor(_ fd: Int32) { Glibc_close(fd) }

    static func nonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    static func setOption(_ fd: Int32, _ level: Int32, _ name: Int32, _ value: Int32 = 1) {
        var v = value
        setsockopt(fd, level, name, &v, socklen_t(MemoryLayout<Int32>.size))
    }

    static func noSigPipe(_ fd: Int32) {
        #if canImport(Darwin)
        setOption(fd, SOL_SOCKET, SO_NOSIGPIPE)
        #endif
    }

    static func bind(_ fd: Int32, _ address: SocketAddress) throws {
        var a = address.sockaddr
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc_bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        try check(r, "bind \(address)")
    }

    static func localAddress(_ fd: Int32) -> SocketAddress? {
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let r = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return r == 0 ? SocketAddress(a) : nil
    }

    static func peerAddress(_ fd: Int32) -> SocketAddress? {
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let r = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &len) } }
        return r == 0 ? SocketAddress(a) : nil
    }

    /// Writes what the socket takes: the count, 0 when full, -1 when broken.
    static func send(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) -> Int {
        let n = Glibc_send(fd, bytes.baseAddress, bytes.count, SEND_FLAGS)
        if n >= 0 { return n }
        return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? 0 : -1
    }
}

// libc names that clash with method names here.
@inline(__always) private func Glibc_bind(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ l: socklen_t) -> Int32 { bind(fd, a, l) }
@inline(__always) private func Glibc_send(_ fd: Int32, _ b: UnsafeRawPointer?, _ n: Int, _ f: Int32) -> Int { send(fd, b, n, f) }
@inline(__always) private func Glibc_close(_ fd: Int32) { _ = close(fd) }
@inline(__always) private func Glibc_connect(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ l: socklen_t) -> Int32 { connect(fd, a, l) }

/// A non-blocking UDP socket.
public final class UDPSocket {
    public let fd: Int32
    public let address: SocketAddress

    /// Binds `address` (ip 0 for every interface, port 0 for any).
    public init(bind address: SocketAddress, broadcast: Bool = true) throws {
        fd = socket(AF_INET, SOCK_DGRAM_, 0)
        try Sock.check(fd, "socket")
        Sock.setOption(fd, SOL_SOCKET, SO_REUSEADDR)
        if broadcast { Sock.setOption(fd, SOL_SOCKET, SO_BROADCAST) }
        Sock.nonBlocking(fd)
        do { try Sock.bind(fd, address) } catch { Glibc_close(fd); throw error }
        self.address = Sock.localAddress(fd) ?? address
    }

    deinit { Glibc_close(fd) }

    @discardableResult
    public func send(_ bytes: [UInt8], to address: SocketAddress) -> Bool {
        var a = address.sockaddr
        let n = bytes.withUnsafeBytes { b in
            withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, b.baseAddress, b.count, SEND_FLAGS, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
        return n == bytes.count
    }

    /// One datagram, or nil when none is waiting.
    public func receive(max: Int = 2048) -> (bytes: [UInt8], from: SocketAddress)? {
        var buf = [UInt8](repeating: 0, count: max)
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = buf.withUnsafeMutableBytes { b in
            withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(fd, b.baseAddress, b.count, 0, $0, &len)
            } }
        }
        guard n >= 0 else { return nil }
        return (Array(buf[0..<n]), SocketAddress(a))
    }
}

/// A listening TCP socket.
public final class TCPListener {
    public let fd: Int32
    public let address: SocketAddress

    public init(bind address: SocketAddress, backlog: Int32 = 16) throws {
        fd = socket(AF_INET, SOCK_STREAM_, 0)
        try Sock.check(fd, "socket")
        Sock.setOption(fd, SOL_SOCKET, SO_REUSEADDR)
        Sock.nonBlocking(fd)
        do {
            try Sock.bind(fd, address)
            try Sock.check(listen(fd, backlog), "listen")
        } catch {
            Glibc_close(fd)
            throw error
        }
        self.address = Sock.localAddress(fd) ?? address
    }

    deinit { Glibc_close(fd) }

    /// A waiting connection (non-blocking, no SIGPIPE), or nil.
    public func accept() -> (fd: Int32, peer: SocketAddress)? {
        var a = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let c = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glance_accept(fd, $0, &len) } }
        guard c >= 0 else { return nil }
        Sock.nonBlocking(c)
        Sock.noSigPipe(c)
        Sock.setOption(c, Int32(IPPROTO_TCP), TCP_NODELAY)
        return (c, SocketAddress(a))
    }
}

@inline(__always) private func Glance_accept(_ fd: Int32, _ a: UnsafeMutablePointer<sockaddr>, _ l: UnsafeMutablePointer<socklen_t>) -> Int32 { accept(fd, a, l) }

/// Dials `address` and waits up to `timeout` seconds. Returns a connected,
/// non-blocking socket.
public func tcpConnect(_ address: SocketAddress, from local: SocketAddress? = nil, timeout: Double) throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM_, 0)
    try Sock.check(fd, "socket")
    if let local {
        do { try Sock.bind(fd, local) } catch { Glibc_close(fd); throw error }
    }
    Sock.nonBlocking(fd)
    Sock.noSigPipe(fd)
    Sock.setOption(fd, Int32(IPPROTO_TCP), TCP_NODELAY)
    var a = address.sockaddr
    let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc_connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    if r < 0 && errno != EINPROGRESS {
        let e = errno
        Glibc_close(fd)
        throw SocketError.system("connect \(address)", e)
    }
    var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
    let ready = poll(&p, 1, Int32(timeout * 1000))
    if ready <= 0 {
        Glibc_close(fd)
        throw SocketError.timedOut
    }
    var err: Int32 = 0
    var len = socklen_t(MemoryLayout<Int32>.size)
    getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
    if err != 0 {
        Glibc_close(fd)
        throw SocketError.system("connect \(address)", err)
    }
    return fd
}

/// A connected TCP socket with its own I/O thread: `write` never blocks
/// (bytes queue), received bytes go to `onReceive` on that thread, and
/// `onClose` fires once. Used by both ends of the wireless link.
public final class StreamConnection: @unchecked Sendable {
    public let fd: Int32
    public let peer: SocketAddress?
    /// On the I/O thread.
    public var onReceive: (([UInt8]) -> Void)?
    /// Once, on the I/O thread. nil error: closed from this side.
    public var onClose: ((Error?) -> Void)?

    private let lock = NSLock()
    private var outbox: [UInt8] = []
    private var outOffset = 0
    private var closing = false
    private var closeError: Error?
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1
    private var started = false

    /// Takes ownership of a connected socket.
    public init(fd: Int32) {
        self.fd = fd
        peer = Sock.peerAddress(fd)
        Sock.nonBlocking(fd)
        var pipeFDs: [Int32] = [0, 0]
        if pipe(&pipeFDs) == 0 {
            wakeRead = pipeFDs[0]
            wakeWrite = pipeFDs[1]
            Sock.nonBlocking(wakeRead)
            Sock.nonBlocking(wakeWrite)
        }
    }

    /// Starts the I/O thread. Set the callbacks first.
    public func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        lock.unlock()
        let t = Thread { [self] in ioLoop() }
        t.name = "glance.wireless.\(peer?.description ?? "socket")"
        t.start()
    }

    /// Bytes queued and not yet taken by the socket.
    public var backlog: Int { lock.withLock { outbox.count - outOffset } }

    public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lock.withLock {
            guard !closing else { return }
            outbox += bytes
        }
        wake()
    }

    /// Closes after nothing more is read; queued bytes get a moment to go out
    /// only when `flush`. `error` is what `onClose` reports.
    public func close(error: Error? = nil, flush: Bool = false) {
        lock.withLock {
            guard !closing else { return }
            closing = true
            closeError = error
            if !flush { outbox.removeAll(); outOffset = 0 }
        }
        wake()
    }

    private func wake() {
        var b: UInt8 = 1
        _ = Glance_pipeWrite(wakeWrite, &b, 1)
    }

    private func ioLoop() {
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        var exitError: Error?
        var drainUntil: Double?
        loop: while true {
            let (isClosing, hasOutput, err) = lock.withLock { (closing, outbox.count > outOffset, closeError) }
            if isClosing {
                exitError = err
                if !hasOutput { break }
                let now = ProcessInfo.processInfo.systemUptime
                if drainUntil == nil { drainUntil = now + 0.3 }
                if now > drainUntil! { break }
            }
            var fds = [pollfd(fd: fd, events: Int16(POLLIN) | (hasOutput ? Int16(POLLOUT) : 0), revents: 0),
                       pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0)]
            let ready = poll(&fds, 2, isClosing ? 50 : -1)
            if ready < 0 {
                if errno == EINTR { continue }
                exitError = SocketError.system("poll", errno)
                break
            }
            if fds[1].revents != 0 {
                var sink = [UInt8](repeating: 0, count: 64)
                while Glance_pipeRead(wakeRead, &sink, sink.count) > 0 {}
            }
            if !isClosing, fds[0].revents & (Int16(POLLIN) | Int16(POLLHUP) | Int16(POLLERR)) != 0 {
                let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
                if n > 0 {
                    onReceive?(Array(buf[0..<n]))
                } else if n == 0 {
                    exitError = SocketError.system("connection closed by peer", ECONNRESET)
                    break
                } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                    exitError = SocketError.system("recv", errno)
                    break
                }
            }
            if fds[0].revents & Int16(POLLOUT) != 0 || (hasOutput && fds[0].revents == 0) {
                let failed: Bool = lock.withLock {
                    while outOffset < outbox.count {
                        let n = outbox.withUnsafeBytes { Sock.send(fd, UnsafeRawBufferPointer(rebasing: $0[outOffset...])) }
                        if n < 0 { return true }
                        if n == 0 { break }
                        outOffset += n
                    }
                    if outOffset == outbox.count {
                        outbox.removeAll(keepingCapacity: true)
                        outOffset = 0
                    } else if outOffset > 1 << 20 {
                        outbox.removeFirst(outOffset)
                        outOffset = 0
                    }
                    return false
                }
                if failed {
                    exitError = SocketError.system("send", errno)
                    break
                }
            }
        }
        lock.withLock {
            closing = true
            outbox.removeAll()
        }
        Glibc_close(fd)
        Glibc_close(wakeRead)
        Glibc_close(wakeWrite)
        onClose?(exitError)
        onClose = nil
        onReceive = nil
    }
}

#endif

#if !os(Windows)
@inline(__always) private func Glance_pipeWrite(_ fd: Int32, _ b: UnsafeRawPointer, _ n: Int) -> Int { write(fd, b, n) }
@inline(__always) private func Glance_pipeRead(_ fd: Int32, _ b: UnsafeMutableRawPointer, _ n: Int) -> Int { read(fd, b, n) }
#endif

/// The host end of an authenticated wireless link, as a `ByteTransport`:
/// writes are sealed into records, records are opened and their plaintext
/// delivered. A connection that goes silent for `deadAfter` seconds (a board
/// that lost power sends no FIN), or that stops taking bytes, is closed so
/// that the engine notices and the board can dial again.
public final class SecureTransport: ByteTransport, @unchecked Sendable {
    public var onReceive: ((Data) -> Void)? {
        get { lock.withLock { receiveHandler } }
        set {
            let pending: [Data] = lock.withLock {
                receiveHandler = newValue
                defer { early.removeAll() }
                return newValue == nil ? [] : early
            }
            for d in pending { newValue?(d) }
        }
    }
    public var onClose: ((Error?) -> Void)? {
        get { lock.withLock { closeHandler } }
        set {
            let fire: Error?? = lock.withLock {
                closeHandler = newValue
                if let e = closedWith, newValue != nil, !closeDelivered { closeDelivered = true; return .some(e) }
                return nil
            }
            if let e = fire { newValue?(e) }
        }
    }

    public let connection: StreamConnection
    public let channel: SecureChannel
    public let peer: SocketAddress?
    /// Seconds without a byte from the board before the link counts as dead.
    public var deadAfter: Double
    /// Queued bytes the board has not taken before the link counts as stuck.
    public var maxBacklog = 512 * 1024

    private let lock = NSLock()
    private var receiveHandler: ((Data) -> Void)?
    private var closeHandler: ((Error?) -> Void)?
    private var early: [Data] = []
    private var closedWith: Error??
    private var closeDelivered = false
    private var lastHeard: Double
    private var watchdog: DispatchSourceTimer?
    private let clock: () -> Double

    public struct Dead: Error, CustomStringConvertible {
        public var reason: String
        public var description: String { reason }
    }

    /// - Parameters:
    ///   - leftover: plaintext that arrived with the end of the handshake.
    public init(connection: StreamConnection, channel: SecureChannel, leftover: [UInt8] = [], deadAfter: Double = 8,
                clock: @escaping () -> Double = { Uptime.seconds }) {
        self.connection = connection
        self.channel = channel
        self.peer = connection.peer
        self.deadAfter = deadAfter
        self.clock = clock
        lastHeard = clock()
        if !leftover.isEmpty { early.append(Data(leftover)) }
        connection.onReceive = { [weak self] bytes in self?.received(bytes) }
        connection.onClose = { [weak self] error in self?.finished(error) }
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now() + 0.5, repeating: 0.5)
        t.setEventHandler { [weak self] in self?.checkAlive() }
        t.resume()
        watchdog = t
    }

    deinit { watchdog?.cancel() }

    /// Starts reading (after the callbacks are set).
    public func start() { connection.start() }

    public func write(_ data: Data) {
        let sealed: [UInt8] = lock.withLock { channel.seal(Array(data)) }
        connection.write(sealed)
    }

    public func close() { connection.close(error: nil, flush: true) }

    private func received(_ bytes: [UInt8]) {
        let (out, failure): (SecureChannel.Output, SecureChannel.Failure?) = lock.withLock {
            lastHeard = clock()
            let o = channel.push(bytes)
            return (o, channel.failure)
        }
        if !out.delivered.isEmpty { deliver(Data(out.delivered)) }
        if let failure { connection.close(error: failure) }
    }

    private func deliver(_ d: Data) {
        let h: ((Data) -> Void)? = lock.withLock {
            if receiveHandler == nil { early.append(d) }
            return receiveHandler
        }
        h?(d)
    }

    private func checkAlive() {
        let (silent, backlog) = lock.withLock { (clock() - lastHeard, connection.backlog) }
        if silent >= deadAfter {
            connection.close(error: Dead(reason: "no data for \(Int(silent)) s"))
        } else if backlog > maxBacklog {
            connection.close(error: Dead(reason: "board stopped reading (\(backlog / 1024) KB queued)"))
        }
    }

    private func finished(_ error: Error?) {
        watchdog?.cancel()
        let h: ((Error?) -> Void)? = lock.withLock {
            closedWith = .some(error)
            guard let h = closeHandler, !closeDelivered else { return nil }
            closeDelivered = true
            return h
        }
        h?(error)
    }
}
