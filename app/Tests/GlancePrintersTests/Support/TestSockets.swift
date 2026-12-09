import Foundation

#if os(Windows)
import GlanceCore
import WinSDK

@testable import GlancePrinters

/// Windows: the same helpers on Winsock.
enum TestSockets {
    /// A listening TCP socket on a free port of 127.0.0.1.
    static func listenOnLoopback() throws -> (socket: SOCKET, port: Int) {
        WinSock.start()
        let s = socket(AF_INET, Int32(SOCK_STREAM), 0)
        guard s != INVALID_SOCKET else { throw TestCertificate.Failure(description: "no socket") }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, length) == 0 && listen(s, 16) == 0 && getsockname(s, $0, &length) == 0 }
        }
        guard ok else {
            closesocket(s)
            throw TestCertificate.Failure(description: "could not listen on 127.0.0.1")
        }
        return (s, Int(UInt16(bigEndian: address.sin_port)))
    }

    /// Whether `s` has something to read (or a connection to accept) within `milliseconds`.
    static func readable(_ s: SOCKET, milliseconds: Int) -> Bool {
        var set = fd_set()
        set.fd_count = 1
        set.fd_array.0 = s
        var limit = timeval(tv_sec: Int32(milliseconds / 1000), tv_usec: Int32(milliseconds % 1000 * 1000))
        return select(0, &set, nil, nil, &limit) > 0
    }

    /// A server that is not TLS: it answers every connection with `greeting`
    /// in the clear and closes. Returns its port and a way to stop it.
    static func plainServer(greeting: String) throws -> (port: Int, stop: @Sendable () -> Void) {
        let (listening, port) = try listenOnLoopback()
        let stopped = Flag()
        Thread {
            while !stopped.isSet {
                guard readable(listening, milliseconds: 50) else { continue }
                let client = accept(listening, nil, nil)
                guard client != INVALID_SOCKET else { continue }
                let bytes = Array(greeting.utf8)
                _ = bytes.withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { send(client, $0.baseAddress, Int32($0.count), 0) } }
                Thread.sleep(forTimeInterval: 0.05)
                closesocket(client)
            }
            closesocket(listening)
        }.start()
        return (port, { stopped.set() })
    }

    /// A plain TCP connection as a `ByteStream`: the tests' end behind the
    /// TLS proxy.
    final class PlainStream: ByteStream, @unchecked Sendable {
        private let s: SOCKET
        private let lock = NSLock()
        private var closed = false

        init(_ s: SOCKET) { self.s = s }
        deinit { close() }

        func read(max: Int, timeout: Double) throws -> [UInt8] {
            guard !isClosed else { throw StreamError.closed }
            guard TestSockets.readable(s, milliseconds: Int(timeout * 1000)) else { return [] }
            var buffer = [UInt8](repeating: 0, count: Swift.max(1, max))
            let n = buffer.withUnsafeMutableBufferPointer { $0.withMemoryRebound(to: CChar.self) { recv(s, $0.baseAddress, Int32($0.count), 0) } }
            guard n > 0 else { throw StreamError.closed }
            return Array(buffer[0..<Int(n)])
        }

        func write(_ bytes: [UInt8], timeout: Double) throws {
            guard !isClosed else { throw StreamError.closed }
            var sent = 0
            while sent < bytes.count {
                let n = bytes[sent...].withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { send(s, $0.baseAddress, Int32($0.count), 0) } }
                guard n > 0 else { throw StreamError.closed }
                sent += Int(n)
            }
        }

        private var isClosed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return closed
        }

        func close() {
            lock.lock()
            let was = closed
            closed = true
            lock.unlock()
            if !was {
                shutdown(s, Int32(SD_SEND))
                closesocket(s)
            }
        }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }
    }

    /// Sends one UDP datagram to a port of this computer.
    static func sendDatagram(_ datagram: [UInt8], toLoopbackPort port: UInt16) {
        WinSock.start()
        let s = socket(AF_INET, Int32(SOCK_DGRAM), 0)
        guard s != INVALID_SOCKET else { return }
        defer { closesocket(s) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { to in
                datagram.withUnsafeBufferPointer {
                    $0.withMemoryRebound(to: CChar.self) { sendto(s, $0.baseAddress, Int32($0.count), 0, to, Int32(MemoryLayout<sockaddr_in>.size)) }
                }
            }
        }
    }
}
#else
#if canImport(Glibc)
import Glibc
private let streamSocket = Int32(SOCK_STREAM.rawValue)
private let datagramSocket = Int32(SOCK_DGRAM.rawValue)
#else
import Darwin
private let streamSocket = SOCK_STREAM
private let datagramSocket = SOCK_DGRAM
#endif

/// Plain socket calls for the tests, kept out of the test cases (inside
/// one, `bind` means something else on macOS).
enum TestSockets {
    private static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return address
    }

    /// A listening TCP socket on a free port of 127.0.0.1.
    static func listenOnLoopback() throws -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, streamSocket, 0)
        guard fd >= 0 else { throw TestCertificate.Failure(description: "no socket") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = loopback(port: 0)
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

    /// A server that is not TLS: it answers every connection with `greeting`
    /// in the clear and closes. Returns its port and a way to stop it.
    static func plainServer(greeting: String) throws -> (port: Int, stop: @Sendable () -> Void) {
        let (fd, port) = try listenOnLoopback()
        let stopped = Flag()
        Thread {
            while !stopped.isSet {
                var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&p, 1, 50) > 0 else { continue }
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                let bytes = Array(greeting.utf8)
                _ = write(client, bytes, bytes.count)
                // Long enough for the client to read it before the close.
                Thread.sleep(forTimeInterval: 0.05)
                close(client)
            }
            close(fd)
        }.start()
        return (port, { stopped.set() })
    }

    /// Sends one UDP datagram to a port of this computer.
    static func sendDatagram(_ datagram: [UInt8], toLoopbackPort port: UInt16) {
        let fd = socket(AF_INET, datagramSocket, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var address = loopback(port: port)
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, datagram, datagram.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }
    }
}
#endif
