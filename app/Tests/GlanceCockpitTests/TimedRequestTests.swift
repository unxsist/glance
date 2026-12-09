import Foundation
import GlanceCore
import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif

@testable import GlanceCockpit

/// A stopped or hung server must show up within the request's own limit,
/// not the session's minute: the T3 Code and OpenCode clients send on the
/// shared session.
final class TimedRequestTests: XCTestCase {
    func testASilentServerEndsARequestWithinItsOwnLimit() async throws {
        let socket = try LoopbackSocket(listening: true)
        defer { socket.close() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(socket.port)/global/health")!)
        request.timeoutInterval = 1.5
        let start = Date()
        do {
            _ = try await TimedRequests.data(for: request, on: .shared)
            XCTFail("a server that never answers gave an answer")
        } catch {}
        let took = Date().timeIntervalSince(start)
        XCTAssertLessThan(took, 8, "took \(took) s")
    }

    func testAStoppedOpenCodeServerShowsWithinSeconds() async throws {
        // A port that was just free: nothing listens there now.
        let socket = try LoopbackSocket(listening: false)
        let port = socket.port
        socket.close()
        let client = OpenCodeClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, password: "pw")
        let start = Date()
        do {
            _ = try await client.send("GET", "/global/health")
            XCTFail("a stopped server answered")
        } catch {}
        let took = Date().timeIntervalSince(start)
        XCTAssertLessThan(took, 12, "took \(took) s; the client's own limit is 10 s")
    }

    func testAStoppedT3ServerShowsWithinSeconds() async throws {
        let socket = try LoopbackSocket(listening: false)
        let port = socket.port
        socket.close()
        let start = Date()
        do {
            _ = try await T3Client.environment(at: URL(string: "http://127.0.0.1:\(port)")!)
            XCTFail("a stopped server answered")
        } catch {
            guard case T3Error.unreachable? = error as? T3Error else { return XCTFail("expected unreachable, got \(error)") }
        }
        let took = Date().timeIntervalSince(start)
        XCTAssertLessThan(took, 10, "took \(took) s; the request's own limit is 8 s")
    }

    func testOtherSystemsUseTheSessionAsItIs() {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:1/")!)
        request.timeoutInterval = 2
        let picked = TimedRequests.session(for: request, on: .shared)
        #if os(Windows)
        XCTAssertFalse(picked === URLSession.shared)
        XCTAssertEqual(picked.configuration.timeoutIntervalForRequest, 2)
        XCTAssertTrue(picked === TimedRequests.session(for: request, on: .shared), "one session per limit, reused")
        #else
        XCTAssertTrue(picked === URLSession.shared)
        #endif
        request.timeoutInterval = 600
        XCTAssertTrue(TimedRequests.session(for: request, on: .shared) === URLSession.shared, "a longer limit than the session's changes nothing")
        XCTAssertEqual(URLSession.shared.configuration.timeoutIntervalForRequest, 60, "the shared session itself is left as it was")
    }
}

/// A TCP socket bound to a free port of 127.0.0.1, listening (and never
/// accepting, so a request on it hangs) or not.
private final class LoopbackSocket {
    let port: Int
    #if os(Windows)
    private var handle: SOCKET
    #else
    private var handle: Int32
    #endif

    struct Failure: Error {}

    init(listening: Bool) throws {
        #if os(Windows)
        WinSock.start()
        handle = WinSDK.socket(AF_INET, Int32(SOCK_STREAM), 0)
        guard handle != INVALID_SOCKET else { throw Failure() }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        let size = Int32(MemoryLayout<sockaddr_in>.size)
        #else
        #if canImport(Glibc)
        handle = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        handle = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard handle >= 0 else { throw Failure() }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        #endif
        let fd = handle
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        guard bound == 0, !listening || listen(fd, 4) == 0 else { throw Failure() }
        var length = size
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    func close() {
        #if os(Windows)
        closesocket(handle)
        #elseif canImport(Glibc)
        _ = Glibc.close(handle)
        #else
        _ = Darwin.close(handle)
        #endif
    }
}
