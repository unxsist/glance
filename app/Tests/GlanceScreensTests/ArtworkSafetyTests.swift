import Foundation
import GlanceCore
import XCTest
#if os(Windows)
import WinSDK
#endif

@testable import GlanceScreens

/// Cover art comes from whatever URL a media player (or a web page playing
/// media) hands over: it must not hang, exhaust memory or reach this
/// machine's own services.
final class ArtworkSafetyTests: XCTestCase {
    /// A 16x16 baseline JPEG whose frame header claims 65000x65000.
    static let jpegBomb: Data = {
        var b = [UInt8](Data(base64Encoded: tinyJPEG)!)
        let sof = (0..<b.count - 1).first { b[$0] == 0xFF && b[$0 + 1] == 0xC0 }!
        b[sof + 5] = 0xFD; b[sof + 6] = 0xE8; b[sof + 7] = 0xFD; b[sof + 8] = 0xE8
        return Data(b)
    }()

    func testAHugeJPEGIsRefusedBeforeAnythingIsAllocated() async {
        let started = Date()
        XCTAssertNil(JPEGDecoder.decodeFile([UInt8](Self.jpegBomb)))
        let decoded = await Artwork.decode(Self.jpegBomb, runner: HostProcess())
        XCTAssertNil(decoded)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertNotNil(JPEGDecoder.decodeFile([UInt8](Data(base64Encoded: Self.tinyJPEG)!)), "an ordinary JPEG still decodes")
    }

    /// A QOI header with two 32-bit sides: multiplying them trapped.
    func testAQOIWithHugeSidesIsRefusedWithoutTrapping() {
        var b: [UInt8] = [0x71, 0x6F, 0x69, 0x66, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 4, 0]
        b += [UInt8](repeating: 0, count: 7) + [1]
        XCTAssertThrowsError(try MediaLoader.decode(Data(b), ext: "qoi"))
    }

    func testDevicesAndFIFOsAreNotRead() async {
        let started = Date()
        let zero = await Artwork.fetch("file:///dev/zero")
        XCTAssertNil(zero)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testThisMachinesOwnServicesAreNotFetched() async {
        for url in ["http://127.0.0.1:47474/v1/health", "http://localhost/x.png", "http://[::1]/x.png", "http://169.254.169.254/latest/meta-data",
                    "http://192.168.1.1/cover.png", "http://10.0.0.1/a.jpg", "http://0.0.0.0:47474/"] {
            XCTAssertFalse(Artwork.mayFetch(URL(string: url)!), url)
        }
        XCTAssertTrue(Artwork.mayFetch(URL(string: "https://i.scdn.co/image/ab67616d0000b273")!))
    }

    /// A server that never stops sending: the fetch gives up at the size cap.
    func testAnEndlessDownloadStopsAtTheCap() async throws {
        let server = try EndlessServer()
        server.start()
        defer { server.stop() }
        let started = Date()
        let data = await Artwork.download(URL(string: "http://127.0.0.1:\(server.port)/cover.jpg")!, maxBytes: 1 << 20, timeout: 20)
        XCTAssertNil(data)
        XCTAssertLessThan(Date().timeIntervalSince(started), 15, "stopped at the cap, not the time limit")
        // Winding the cancelled transfer down is the network library's job.
        // On Windows it reads on until the sender stops, and a sender on this
        // machine outpaces it (one on the internet cannot), holding up every
        // other transfer of the process. The server stops here.
        server.stop()

        let small = try EndlessServer(limit: 100_000)
        small.start()
        defer { small.stop() }
        let got = await Artwork.download(URL(string: "http://127.0.0.1:\(small.port)/cover.jpg")!, maxBytes: 1 << 20, timeout: 20)
        XCTAssertEqual(got?.count, 100_000, "a cover under the cap still arrives")
    }

    static let tinyJPEG = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBQYFBAYGBQYHBwYIChAKCgkJChQODwwQFxQYGBcUFhYaHSUfGhsjHBYWICwgIyYnKSopGR8tMC0oMCUoKSj/2wBDAQcHBwoIChMKChMoGhYaKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCj/wAARCAAQABADASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAf/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAABgj/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCdABykX//Z"
}

#if os(Windows)
/// Answers every connection with an endless response body (Winsock).
final class EndlessServer: @unchecked Sendable {
    let listener: SOCKET
    let port: UInt16
    private var running = true
    private let lock = NSLock()
    private var connections: [SOCKET] = []
    /// Bytes to send before closing; nil never stops.
    let limit: Int?

    init(limit: Int? = nil) throws {
        self.limit = limit
        WinSock.start()
        let s = socket(AF_INET, Int32(SOCK_STREAM), 0)
        var addr = sockaddr_in()
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) == 0 && listen(s, 4) == 0 && getsockname(s, $0, &len) == 0 }
        }
        listener = s
        port = UInt16(bigEndian: addr.sin_port)
    }

    func start() {
        let listener = self.listener
        Thread.detachNewThread { [self] in
            while self.isRunning {
                let c = accept(listener, nil, nil)
                guard c != INVALID_SOCKET else { return }
                self.lock.lock(); self.connections.append(c); self.lock.unlock()
                Thread.detachNewThread {
                    var buf = [CChar](repeating: 0, count: 4096)
                    _ = recv(c, &buf, Int32(buf.count), 0)
                    func send(_ bytes: [UInt8], _ count: Int) -> Bool {
                        bytes.withUnsafeBufferPointer { $0.withMemoryRebound(to: CChar.self) { WinSDK.send(c, $0.baseAddress, Int32(count), 0) > 0 } }
                    }
                    let head = Array("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nConnection: close\r\n\r\n".utf8)
                    _ = send(head, head.count)
                    let chunk = [UInt8](repeating: 0x41, count: 64 * 1024)
                    var sent = 0
                    while sent < (self.limit ?? Int.max) {
                        let n = min(chunk.count, (self.limit ?? Int.max) - sent)
                        guard send(chunk, n) else { break }
                        sent += n
                    }
                    self.lock.lock(); self.connections.removeAll { $0 == c }; self.lock.unlock()
                    closesocket(c)
                }
            }
        }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// Stops listening and ends the connections still open. Once is enough.
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard running else { return }
        running = false
        for c in connections { shutdown(c, Int32(SD_BOTH)) }
        closesocket(listener)
    }
}
#else
/// Answers every connection with an endless response body.
final class EndlessServer: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    private var running = true
    private let lock = NSLock()
    private var connections: [Int32] = []
    /// Bytes to send before closing; nil never stops.
    let limit: Int?

    init(limit: Int? = nil) throws {
        self.limit = limit
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        listen(fd, 4)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        self.fd = fd
        port = UInt16(bigEndian: addr.sin_port)
    }

    func start() {
        let fd = self.fd
        Thread.detachNewThread { [self] in
            while self.isRunning {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { return }
                self.lock.lock(); self.connections.append(c); self.lock.unlock()
                #if canImport(Darwin)
                // The client hangs up mid-body; without this the write raises SIGPIPE.
                var on: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                #endif
                Thread.detachNewThread {
                    var buf = [UInt8](repeating: 0, count: 4096)
                    _ = read(c, &buf, buf.count)
                    // A write after stop() or a hang-up fails instead of raising SIGPIPE.
                    func put(_ bytes: [UInt8], _ count: Int) -> Int {
                        #if os(Linux)
                        send(c, bytes, count, Int32(MSG_NOSIGNAL))
                        #else
                        write(c, bytes, count)
                        #endif
                    }
                    let head = Array("HTTP/1.1 200 OK\r\nContent-Type: image/jpeg\r\nConnection: close\r\n\r\n".utf8)
                    _ = put(head, head.count)
                    let chunk = [UInt8](repeating: 0x41, count: 64 * 1024)
                    var sent = 0
                    while sent < (self.limit ?? Int.max) {
                        let n = min(chunk.count, (self.limit ?? Int.max) - sent)
                        guard put(chunk, n) > 0 else { break }
                        sent += n
                    }
                    self.lock.lock(); self.connections.removeAll { $0 == c }; self.lock.unlock()
                    close(c)
                }
            }
        }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// Stops listening and ends the connections still open. Once is enough.
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard running else { return }
        running = false
        for c in connections { shutdown(c, Int32(SHUT_RDWR)) }
        shutdown(fd, Int32(SHUT_RDWR))
        close(fd)
    }
}
#endif
