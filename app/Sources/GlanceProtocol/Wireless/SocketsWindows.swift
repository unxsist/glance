#if os(Windows)
import Foundation
import GlanceCore
import WinSDK

// The wireless link's sockets on Winsock: the same types and behaviour as
// the POSIX file, descriptors kept as `Int32` (see `WinSock`). `WSAPoll`
// takes only sockets, so the I/O thread wakes through a loopback socket
// (`WinSock.Waker`) instead of a pipe. Windows sockets raise no SIGPIPE.

extension SocketAddress {
    var sockaddr: sockaddr_in {
        var a = sockaddr_in()
        a.sin_family = ADDRESS_FAMILY(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.S_un.S_addr = ip.bigEndian
        return a
    }

    init(_ a: sockaddr_in) {
        self.init(ip: UInt32(bigEndian: a.sin_addr.S_un.S_addr), port: UInt16(bigEndian: a.sin_port))
    }
}

enum Sock {
    static func check(_ result: Int32, _ call: String) throws {
        if result < 0 { throw SocketError.system(call, WinSock.lastError) }
    }

    static func closeDescriptor(_ fd: Int32) { _ = closesocket(WinSock.socket(fd)) }

    static func nonBlocking(_ fd: Int32) {
        var yes: u_long = 1
        _ = ioctlsocket(WinSock.socket(fd), FIONBIO_, &yes)
    }

    static func setOption(_ fd: Int32, _ level: Int32, _ name: Int32, _ value: Int32 = 1) {
        var v = value
        _ = withUnsafePointer(to: &v) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { setsockopt(WinSock.socket(fd), level, name, $0, 4) }
        }
    }

    static func noSigPipe(_ fd: Int32) {}

    static func newSocket(_ type: Int32, _ proto: Int32) throws -> Int32 {
        WinSock.start()
        let s = socket(AF_INET, type, proto)
        guard s != INVALID_SOCKET else { throw SocketError.system("socket", WinSock.lastError) }
        return WinSock.descriptor(s)
    }

    static func bind(_ fd: Int32, _ address: SocketAddress) throws {
        var a = address.sockaddr
        let r = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) {
                WinSDK.bind(WinSock.socket(fd), $0, Int32(MemoryLayout<sockaddr_in>.size))
            }
        }
        try check(r, "bind \(address)")
    }

    static func localAddress(_ fd: Int32) -> SocketAddress? {
        var a = sockaddr_in()
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        let r = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { getsockname(WinSock.socket(fd), $0, &len) }
        }
        return r == 0 ? SocketAddress(a) : nil
    }

    static func peerAddress(_ fd: Int32) -> SocketAddress? {
        var a = sockaddr_in()
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        let r = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { getpeername(WinSock.socket(fd), $0, &len) }
        }
        return r == 0 ? SocketAddress(a) : nil
    }

    /// Writes what the socket takes: the count, 0 when full, -1 when broken.
    static func send(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) -> Int {
        guard let base = bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count > 0 else { return 0 }
        let n = WinSDK.send(WinSock.socket(fd), base, Int32(min(bytes.count, 1 << 30)), 0)
        if n >= 0 { return Int(n) }
        return WinSock.lastError == WSAEWOULDBLOCK ? 0 : -1
    }

    /// Reads into `buffer`: the count, 0 at the end of the stream, -1 when
    /// nothing is waiting (`wouldBlock` true) or on an error.
    static func receive(_ fd: Int32, _ buffer: UnsafeMutableRawBufferPointer) -> (count: Int, wouldBlock: Bool) {
        let n = recv(WinSock.socket(fd), buffer.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(buffer.count), 0)
        if n >= 0 { return (Int(n), false) }
        return (-1, WinSock.lastError == WSAEWOULDBLOCK)
    }
}

/// A non-blocking UDP socket.
public final class UDPSocket {
    public let fd: Int32
    public let address: SocketAddress

    /// Binds `address` (ip 0 for every interface, port 0 for any).
    public init(bind address: SocketAddress, broadcast: Bool = true) throws {
        fd = try Sock.newSocket(Int32(SOCK_DGRAM), Int32(IPPROTO_UDP.rawValue))
        Sock.setOption(fd, SOL_SOCKET, SO_REUSEADDR)
        if broadcast { Sock.setOption(fd, SOL_SOCKET, SO_BROADCAST) }
        Sock.nonBlocking(fd)
        do { try Sock.bind(fd, address) } catch { Sock.closeDescriptor(fd); throw error }
        self.address = Sock.localAddress(fd) ?? address
    }

    deinit { Sock.closeDescriptor(fd) }

    @discardableResult
    public func send(_ bytes: [UInt8], to address: SocketAddress) -> Bool {
        var a = address.sockaddr
        let n = bytes.withUnsafeBytes { b in
            withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) {
                    sendto(WinSock.socket(fd), b.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(b.count), 0,
                           $0, Int32(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return Int(n) == bytes.count
    }

    /// One datagram, or nil when none is waiting.
    public func receive(max: Int = 2048) -> (bytes: [UInt8], from: SocketAddress)? {
        var buf = [UInt8](repeating: 0, count: max)
        var a = sockaddr_in()
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        let n = buf.withUnsafeMutableBytes { b in
            withUnsafeMutablePointer(to: &a) {
                $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) {
                    recvfrom(WinSock.socket(fd), b.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(b.count), 0, $0, &len)
                }
            }
        }
        // WSAECONNRESET here only reports an ICMP "port unreachable" for an
        // earlier send; there is no datagram.
        guard n >= 0 else { return nil }
        return (Array(buf[0..<Int(n)]), SocketAddress(a))
    }
}

/// A listening TCP socket.
public final class TCPListener {
    public let fd: Int32
    public let address: SocketAddress

    public init(bind address: SocketAddress, backlog: Int32 = 16) throws {
        fd = try Sock.newSocket(Int32(SOCK_STREAM), Int32(IPPROTO_TCP.rawValue))
        // Exclusive: on Windows SO_REUSEADDR would let another program take
        // over the port.
        Sock.setOption(fd, SOL_SOCKET, ~SO_REUSEADDR)
        Sock.nonBlocking(fd)
        do {
            try Sock.bind(fd, address)
            try Sock.check(listen(WinSock.socket(fd), backlog), "listen")
        } catch {
            Sock.closeDescriptor(fd)
            throw error
        }
        self.address = Sock.localAddress(fd) ?? address
    }

    deinit { Sock.closeDescriptor(fd) }

    /// A waiting connection (non-blocking), or nil.
    public func accept() -> (fd: Int32, peer: SocketAddress)? {
        var a = sockaddr_in()
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        let c = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) { WinSDK.accept(WinSock.socket(fd), $0, &len) }
        }
        guard c != INVALID_SOCKET else { return nil }
        let client = WinSock.descriptor(c)
        Sock.nonBlocking(client)
        Sock.setOption(client, Int32(IPPROTO_TCP.rawValue), TCP_NODELAY)
        return (client, SocketAddress(a))
    }
}

/// Dials `address` and waits up to `timeout` seconds. Returns a connected,
/// non-blocking socket.
public func tcpConnect(_ address: SocketAddress, from local: SocketAddress? = nil, timeout: Double) throws -> Int32 {
    let fd = try Sock.newSocket(Int32(SOCK_STREAM), Int32(IPPROTO_TCP.rawValue))
    if let local {
        do { try Sock.bind(fd, local) } catch { Sock.closeDescriptor(fd); throw error }
    }
    Sock.nonBlocking(fd)
    Sock.setOption(fd, Int32(IPPROTO_TCP.rawValue), TCP_NODELAY)
    var a = address.sockaddr
    let r = withUnsafePointer(to: &a) {
        $0.withMemoryRebound(to: WinSDK.sockaddr.self, capacity: 1) {
            WinSDK.connect(WinSock.socket(fd), $0, Int32(MemoryLayout<sockaddr_in>.size))
        }
    }
    if r != 0 && WinSock.lastError != WSAEWOULDBLOCK {
        let e = WinSock.lastError
        Sock.closeDescriptor(fd)
        throw SocketError.system("connect \(address)", e)
    }
    // WSAPoll does not report a refused connection (a known Winsock gap), so
    // wait with select, which signals failure in the "except" set.
    var writable = fd_set()
    var failed = fd_set()
    writable.fd_count = 1
    failed.fd_count = 1
    writable.fd_array.0 = WinSock.socket(fd)
    failed.fd_array.0 = WinSock.socket(fd)
    var wait = timeval(tv_sec: Int32(timeout), tv_usec: Int32((timeout - timeout.rounded(.down)) * 1_000_000))
    let ready = select(0, nil, &writable, &failed, &wait)
    if ready <= 0 {
        Sock.closeDescriptor(fd)
        throw SocketError.timedOut
    }
    var err: Int32 = 0
    var len = Int32(MemoryLayout<Int32>.size)
    _ = withUnsafeMutablePointer(to: &err) {
        $0.withMemoryRebound(to: CChar.self, capacity: 4) { getsockopt(WinSock.socket(fd), SOL_SOCKET, SO_ERROR, $0, &len) }
    }
    if err != 0 || failed.fd_count > 0 {
        Sock.closeDescriptor(fd)
        throw SocketError.system("connect \(address)", err != 0 ? err : Int32(WSAECONNREFUSED))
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
    private let waker = WinSock.Waker()
    private var started = false

    /// Takes ownership of a connected socket.
    public init(fd: Int32) {
        self.fd = fd
        peer = Sock.peerAddress(fd)
        Sock.nonBlocking(fd)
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
        waker?.wake()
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
        waker?.wake()
    }

    private func ioLoop() {
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        var exitError: Error?
        var drainUntil: Double?
        let readable = Int16(POLLRDNORM)
        let writable = Int16(POLLWRNORM)
        loop: while true {
            let (isClosing, hasOutput, err) = lock.withLock { (closing, outbox.count > outOffset, closeError) }
            if isClosing {
                exitError = err
                if !hasOutput { break }
                let now = Uptime.seconds
                if drainUntil == nil { drainUntil = now + 0.3 }
                if now > drainUntil! { break }
            }
            var fds: [(fd: Int32, events: Int16, revents: Int16)] = [(fd, readable | (hasOutput ? writable : 0), 0)]
            if let waker { fds.append((waker.fd, readable, 0)) }
            // Without a waker, poll in short steps so writes still go out.
            let ready = WinSock.poll(&fds, isClosing || waker == nil ? 50 : -1)
            if ready < 0 {
                exitError = SocketError.system("poll", WinSock.lastError)
                break
            }
            if fds.count > 1, fds[1].revents != 0 { waker?.drain() }
            let revents = fds[0].revents
            if !isClosing, revents & (readable | Int16(POLLHUP) | Int16(POLLERR)) != 0 {
                let (n, wouldBlock) = buf.withUnsafeMutableBytes { Sock.receive(fd, $0) }
                if n > 0 {
                    onReceive?(Array(buf[0..<n]))
                } else if n == 0 {
                    exitError = SocketError.system("connection closed by peer", Int32(WSAECONNRESET))
                    break
                } else if !wouldBlock {
                    exitError = SocketError.system("recv", WinSock.lastError)
                    break
                }
            }
            if revents & writable != 0 || (hasOutput && revents == 0) {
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
                    exitError = SocketError.system("send", WinSock.lastError)
                    break
                }
            }
        }
        lock.withLock {
            closing = true
            outbox.removeAll()
        }
        Sock.closeDescriptor(fd)
        waker?.close()
        onClose?(exitError)
        onClose = nil
        onReceive = nil
    }
}
#endif
