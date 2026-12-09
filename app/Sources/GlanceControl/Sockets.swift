import Foundation

// Windows: SocketsWindows.swift.
#if !os(Windows)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Thin wrappers over POSIX sockets that paper over the Linux/Darwin
/// differences. Everything is blocking; callers use one thread per connection.
enum Sock {
    struct Failure: Error, CustomStringConvertible {
        var call: String
        var code: Int32
        var description: String { "\(call) failed: \(String(cString: strerror(code)))" }
    }

    /// Error codes for failures found without a system call.
    static let peerGoneCode = EPIPE
    static let timedOutCode = ETIMEDOUT

    #if canImport(Darwin)
    static let streamType = SOCK_STREAM
    static let sendFlags: Int32 = 0
    #else
    static let streamType = Int32(SOCK_STREAM.rawValue)
    static let sendFlags = Int32(MSG_NOSIGNAL)
    #endif

    /// Opens a listening TCP socket on `host` (an IPv4 address; "0.0.0.0" for
    /// every interface). Port 0 picks a free port. Returns the fd and the port.
    static func listen(host: String, port: UInt16) throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, streamType, 0)
        guard fd >= 0 else { throw Failure(call: "socket", code: errno) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        noSigPipe(fd)

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            close(fd)
            throw Failure(call: "inet_pton(\(host))", code: EINVAL)
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw Failure(call: "bind \(host):\(port)", code: code)
        }
        guard Glance_listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw Failure(call: "listen", code: code)
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return (fd, UInt16(bigEndian: actual.sin_port))
    }

    /// Waits up to `timeoutMs` for a connection. Returns nil on timeout.
    static func accept(_ fd: Int32, timeoutMs: Int32) -> (Int32, String)? {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, timeoutMs) > 0 else { return nil }
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let client = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glance_accept(fd, $0, &len) }
        }
        guard client >= 0 else { return nil }
        noSigPipe(client)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN))
        return (client, String(cString: buffer))
    }

    /// Connects to `host:port`, resolving names. Throws on failure.
    static func connect(host: String, port: UInt16, timeout: Double) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = streamType
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let first = result else {
            throw Failure(call: "resolve \(host)", code: status == EAI_SYSTEM ? errno : EHOSTUNREACH)
        }
        defer { freeaddrinfo(result) }
        var lastError: Int32 = ECONNREFUSED
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let info = node {
            node = info.pointee.ai_next
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else { lastError = errno; continue }
            noSigPipe(fd)
            setTimeout(fd, seconds: timeout)
            if Glance_connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 { return fd }
            lastError = errno
            close(fd)
        }
        throw Failure(call: "connect \(host):\(port)", code: lastError)
    }

    static func setTimeout(_ fd: Int32, seconds: Double) {
        let s = max(0.001, seconds)
        var tv = timeval(tv_sec: Int(s), tv_usec: .init(Int((s - s.rounded(.down)) * 1_000_000)))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    static func noSigPipe(_ fd: Int32) {
        #if canImport(Darwin)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// Writes all of `data`. Returns false if the peer went away.
    @discardableResult
    static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < raw.count {
                let n = send(fd, base + sent, raw.count - sent, sendFlags)
                if n <= 0 {
                    if n < 0, errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
    }

    /// Reads up to `max` bytes. Returns empty on EOF, nil on error or timeout.
    static func receive(_ fd: Int32, max: Int = 65536) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: max)
        while true {
            let n = recv(fd, &buffer, max, 0)
            if n < 0, errno == EINTR { continue }
            if n < 0 { return nil }
            return Array(buffer[0..<n])
        }
    }

    static func close(_ fd: Int32) {
        _ = Glance_close(fd)
    }

    static func shutdownBoth(_ fd: Int32) {
        #if canImport(Darwin)
        _ = shutdown(fd, SHUT_RDWR)
        #else
        _ = shutdown(fd, Int32(SHUT_RDWR))
        #endif
    }
}

// The C functions share names with methods above; these aliases keep the
// calls unambiguous inside `Sock`.
#if canImport(Darwin)
private let Glance_listen = Darwin.listen
private let Glance_accept = Darwin.accept
private let Glance_connect = Darwin.connect
private let Glance_close = Darwin.close
#elseif canImport(Glibc)
private let Glance_listen = Glibc.listen
private let Glance_accept = Glibc.accept
private let Glance_connect = Glibc.connect
private let Glance_close = Glibc.close
#else
private let Glance_listen = Musl.listen
private let Glance_accept = Musl.accept
private let Glance_connect = Musl.connect
private let Glance_close = Musl.close
#endif
#endif
