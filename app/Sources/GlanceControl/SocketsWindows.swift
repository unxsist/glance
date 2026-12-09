#if os(Windows)
import Foundation
import GlanceCore
import WinSDK

/// `Sock` on Winsock: the same blocking calls as the POSIX file, with
/// descriptors kept as `Int32` (see `WinSock`). Windows sockets never raise
/// SIGPIPE, so there is nothing to switch off.
enum Sock {
    struct Failure: Error, CustomStringConvertible {
        var call: String
        var code: Int32
        var description: String { "\(call) failed: \(WinSock.errorText(code))" }
    }

    /// Error codes for failures found without a system call.
    static let peerGoneCode = Int32(WSAECONNRESET)
    static let timedOutCode = Int32(WSAETIMEDOUT)

    /// Opens a listening TCP socket on `host` (an IPv4 address; "0.0.0.0" for
    /// every interface). Port 0 picks a free port. Returns the fd and the port.
    static func listen(host: String, port: UInt16) throws -> (Int32, UInt16) {
        WinSock.start()
        let s = WinSDK.socket(AF_INET, Int32(SOCK_STREAM), Int32(IPPROTO_TCP.rawValue))
        guard s != INVALID_SOCKET else { throw Failure(call: "socket", code: WinSock.lastError) }
        // Exclusive, so a second engine cannot bind the same port and steal
        // its connections (SO_REUSEADDR means that on Windows, not "reuse
        // after TIME_WAIT" as on POSIX, where listening sockets do not need it).
        var yes: Int32 = 1
        _ = withUnsafePointer(to: &yes) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) {
                setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE_, $0, 4)
            }
        }
        var addr = sockaddr_in()
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            closesocket(s)
            throw Failure(call: "inet_pton(\(host))", code: Int32(WSAEINVAL))
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            let code = WinSock.lastError
            closesocket(s)
            throw Failure(call: "bind \(host):\(port)", code: code)
        }
        guard WinSDK.listen(s, 64) == 0 else {
            let code = WinSock.lastError
            closesocket(s)
            throw Failure(call: "listen", code: code)
        }
        var actual = sockaddr_in()
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) }
        }
        return (WinSock.descriptor(s), UInt16(bigEndian: actual.sin_port))
    }

    /// Waits up to `timeoutMs` for a connection. Returns nil on timeout.
    static func accept(_ fd: Int32, timeoutMs: Int32) -> (Int32, String)? {
        guard waitReadable(fd, timeoutMs: timeoutMs) > 0 else { return nil }
        var addr = sockaddr_in()
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        let client = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDK.accept(WinSock.socket(fd), $0, &len) }
        }
        guard client != INVALID_SOCKET else { return nil }
        // An accepted socket inherits the listener's flags; keep it blocking.
        var blocking: u_long = 0
        _ = ioctlsocket(client, FIONBIO_, &blocking)
        var buffer = [CChar](repeating: 0, count: 64)
        _ = inet_ntop(AF_INET, &addr.sin_addr, &buffer, buffer.count)
        return (WinSock.descriptor(client), String(cString: buffer))
    }

    /// Connects to `host:port`, resolving names. Throws on failure.
    static func connect(host: String, port: UInt16, timeout: Double) throws -> Int32 {
        WinSock.start()
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = Int32(SOCK_STREAM)
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let first = result else {
            throw Failure(call: "resolve \(host)", code: status == 0 ? Int32(WSAHOST_NOT_FOUND) : status)
        }
        defer { freeaddrinfo(result) }
        var lastError = Int32(WSAECONNREFUSED)
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let info = node {
            node = info.pointee.ai_next
            let s = WinSDK.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard s != INVALID_SOCKET else { lastError = WinSock.lastError; continue }
            let fd = WinSock.descriptor(s)
            setTimeout(fd, seconds: timeout)
            let code = WinSock.connect(s, info.pointee.ai_addr, Int32(info.pointee.ai_addrlen), timeout: timeout)
            if code == 0 { return fd }
            lastError = code
            closesocket(s)
        }
        throw Failure(call: "connect \(host):\(port)", code: lastError)
    }

    static func setTimeout(_ fd: Int32, seconds: Double) {
        // Winsock takes the timeouts as a DWORD of milliseconds.
        var ms = DWORD(max(1, min(seconds * 1000, Double(Int32.max))))
        _ = withUnsafePointer(to: &ms) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { p -> Int32 in
                setsockopt(WinSock.socket(fd), SOL_SOCKET, SO_RCVTIMEO, p, 4)
                return setsockopt(WinSock.socket(fd), SOL_SOCKET, SO_SNDTIMEO, p, 4)
            }
        }
    }

    /// `poll` for one descriptor and reading: >0 ready, 0 timeout, <0 error.
    static func waitReadable(_ fd: Int32, timeoutMs: Int32) -> Int32 {
        var fds = [(fd: fd, events: Int16(POLLRDNORM), revents: Int16(0))]
        return WinSock.poll(&fds, timeoutMs)
    }

    /// Writes all of `data`. Returns false if the peer went away.
    @discardableResult
    static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return true }
            var sent = 0
            while sent < raw.count {
                let n = send(WinSock.socket(fd), base + sent, Int32(min(raw.count - sent, 1 << 30)), 0)
                if n <= 0 { return false }
                sent += Int(n)
            }
            return true
        }
    }

    /// Reads up to `max` bytes. Returns empty on EOF, nil on error or timeout.
    static func receive(_ fd: Int32, max: Int = 65536) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: max)
        let n = buffer.withUnsafeMutableBytes {
            recv(WinSock.socket(fd), $0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(max), 0)
        }
        if n < 0 { return nil }
        return Array(buffer[0..<Int(n)])
    }

    static func close(_ fd: Int32) {
        _ = closesocket(WinSock.socket(fd))
    }

    static func shutdownBoth(_ fd: Int32) {
        _ = shutdown(WinSock.socket(fd), SD_BOTH)
    }
}

/// `SO_EXCLUSIVEADDRUSE`, `~SO_REUSEADDR` in the headers, which Swift does
/// not import.
let SO_EXCLUSIVEADDRUSE_: Int32 = ~SO_REUSEADDR
#endif
