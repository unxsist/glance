import Foundation

#if os(Windows)
import GlanceCore
import WinSDK

/// Windows: only what the tests that run there use.
enum TestSockets {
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
