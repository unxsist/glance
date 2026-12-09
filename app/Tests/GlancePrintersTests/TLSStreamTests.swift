import Foundation
import XCTest

@testable import GlancePrinters

#if os(Windows)
final class TLSStreamTests: XCTestCase {
    func testNotOnWindows() throws {
        throw XCTSkip("printer TLS is not implemented on Windows yet (it would use SChannel)")
    }
}
#else
/// The TLS connection by itself: the fingerprint it reports, the pin it
/// requires, and bytes both ways with deadlines. Against a TLS server on
/// this computer with a certificate made for the test.
final class TLSStreamTests: XCTestCase {
    var servers: [TestTLSServer] = []
    var stops: [@Sendable () -> Void] = []

    override func tearDown() {
        for server in servers { server.stop() }
        for stop in stops { stop() }
        servers = []
        stops = []
    }

    /// Counts what clients send inside TLS.
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
        func add(_ n: Int) {
            lock.lock()
            count += n
            lock.unlock()
        }
    }

    /// A server that sends back whatever it receives.
    func echo(certificate name: String = "printer-a", received: Counter? = nil) throws -> TestTLSServer {
        let server = try TestTLSServer(certificate: try TestCertificate.named(name)) { stream in
            while let bytes = try? stream.read(max: 65536, timeout: 0.2) {
                guard !bytes.isEmpty else { continue }
                received?.add(bytes.count)
                guard (try? stream.write(bytes, timeout: 5)) != nil else { return }
            }
        }
        servers.append(server)
        return server
    }

    func target(_ server: TestTLSServer, pin: String?) -> TLSTarget {
        var t = TLSTarget(host: "127.0.0.1", port: server.port, serverName: "01S00A000000000", pin: pin)
        t.connectTimeout = 4
        return t
    }

    func testTheFingerprintIsTheOneOpenSSLPrints() throws {
        let certificate = try TestCertificate.named("printer-a")
        let stream = try TLS.connect(target(try echo(), pin: nil))
        defer { stream.close() }
        XCTAssertEqual(stream.peerFingerprint, certificate.fingerprint)
        XCTAssertTrue(stream.peerFingerprint.hasPrefix("sha256:"))
        XCTAssertEqual(stream.peerFingerprint.count, 7 + 64)
    }

    func testTheRememberedCertificateIsAcceptedHoweverItIsWritten() throws {
        let server = try echo()
        let pin = try TestCertificate.named("printer-a").fingerprint
        let bare = String(pin.dropFirst(7))
        var colons = ""
        for (i, ch) in bare.uppercased().enumerated() { colons += (i > 0 && i % 2 == 0 ? ":" : "") + String(ch) }
        for written in [pin, bare, colons, "SHA256:" + bare.uppercased()] {
            let stream = try TLS.connect(target(server, pin: written))
            XCTAssertEqual(stream.peerFingerprint, pin)
            stream.close()
        }
    }

    func testAnotherCertificateIsRefusedBeforeAnythingIsSent() throws {
        let received = Counter()
        let server = try echo(certificate: "printer-b", received: received)
        let remembered = try TestCertificate.named("printer-a").fingerprint
        let shown = try TestCertificate.named("printer-b").fingerprint
        XCTAssertNotEqual(remembered, shown)
        XCTAssertThrowsError(try TLS.connect(target(server, pin: remembered))) {
            XCTAssertEqual($0 as? StreamError, .certificateChanged(expected: remembered, found: shown))
        }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertGreaterThanOrEqual(server.accepted, 1)
        XCTAssertEqual(received.value, 0)
        // Nearly right is wrong.
        let nearly = String(shown.dropLast()) + (shown.hasSuffix("0") ? "1" : "0")
        XCTAssertThrowsError(try TLS.connect(target(server, pin: nearly)))
        XCTAssertThrowsError(try TLS.connect(target(server, pin: "sha256:")))
    }

    func testBytesBothWays() throws {
        let stream = try TLS.connect(target(try echo(), pin: nil))
        defer { stream.close() }
        // A status report is tens of kilobytes; this is several TLS records.
        var sent = [UInt8](repeating: 0, count: 300_000)
        for i in sent.indices { sent[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i / 251) }
        try stream.write(Array(sent[0..<5]), timeout: 5)
        try stream.write(Array(sent[5...]), timeout: 5)
        var got: [UInt8] = []
        let deadline = Date().addingTimeInterval(10)
        while got.count < sent.count, Date() < deadline { got += try stream.read(max: 65536, timeout: 0.5) }
        XCTAssertEqual(got.count, sent.count)
        XCTAssertTrue(got == sent)
    }

    func testTLS13WhenNotCapped() throws {
        var t = target(try echo(), pin: try TestCertificate.named("printer-a").fingerprint)
        t.capAtTLS12 = false
        let stream = try TLS.connect(t)
        defer { stream.close() }
        try stream.write([1, 2, 3], timeout: 5)
        var got: [UInt8] = []
        let deadline = Date().addingTimeInterval(5)
        while got.count < 3, Date() < deadline { got += try stream.read(max: 16, timeout: 0.5) }
        XCTAssertEqual(got, [1, 2, 3])
    }

    func testAReadWaitsAsLongAsAskedAndNoLonger() throws {
        let stream = try TLS.connect(target(try echo(), pin: nil))
        defer { stream.close() }
        let start = Date()
        XCTAssertEqual(try stream.read(max: 100, timeout: 0.3), [])
        let took = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(took, 0.25)
        XCTAssertLessThan(took, 3)
    }

    func testAServerThatHangsUp() throws {
        let server = try TestTLSServer(certificate: try TestCertificate.named("printer-a")) { stream in
            try? stream.write(Array("bye".utf8), timeout: 5)
        }
        servers.append(server)
        let stream = try TLS.connect(target(server, pin: nil))
        defer { stream.close() }
        var got: [UInt8] = []
        var ended = false
        let deadline = Date().addingTimeInterval(5)
        while !ended, Date() < deadline {
            do { got += try stream.read(max: 16, timeout: 0.2) } catch {
                XCTAssertEqual(error as? StreamError, .closed)
                ended = true
            }
        }
        XCTAssertTrue(ended, "the end of the connection is an error, not an endless silence")
        XCTAssertEqual(got, Array("bye".utf8), "what was sent before the goodbye still arrives")
        // Once closed here, reading and writing say so.
        stream.close()
        XCTAssertThrowsError(try stream.read(max: 1, timeout: 0.1))
        XCTAssertThrowsError(try stream.write([0], timeout: 0.1))
    }

    func testNothingListening() throws {
        let server = try echo()
        let t = target(server, pin: nil)
        server.stop()
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertThrowsError(try TLS.connect(t)) {
            guard case .unreachable? = $0 as? StreamError else { return XCTFail("expected unreachable, got \($0)") }
        }
    }

    func testAServerThatIsNotTLS() throws {
        let plain = try TestSockets.plainServer(greeting: "HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n")
        stops.append(plain.stop)
        var t = TLSTarget(host: "127.0.0.1", port: plain.port, pin: nil)
        t.connectTimeout = 3
        XCTAssertThrowsError(try TLS.connect(t)) {
            guard let error = $0 as? StreamError else { return XCTFail("\($0)") }
            #if os(Linux)
            guard case .handshake = error else { return XCTFail("expected a failed handshake, got \(error)") }
            #else
            // Network.framework's wording for this varies; it must not connect.
            XCTAssertNotEqual(error, .unsupported)
            #endif
        }
    }

    func testFingerprintsCompareWithoutCaseColonsOrPrefix() {
        let a = "sha256:" + String(repeating: "ab", count: 32)
        XCTAssertTrue(TLS.sameFingerprint(a, String(repeating: "AB", count: 32)))
        XCTAssertTrue(TLS.sameFingerprint(a, Array(repeating: "AB", count: 32).joined(separator: ":")))
        XCTAssertTrue(TLS.sameFingerprint(a, "SHA256:" + Array(repeating: "ab", count: 32).joined(separator: " ")))
        XCTAssertFalse(TLS.sameFingerprint(a, "sha256:" + String(repeating: "ab", count: 31) + "ac"))
        XCTAssertFalse(TLS.sameFingerprint(a, String(repeating: "ab", count: 31)), "a shorter one is not a prefix match")
        XCTAssertFalse(TLS.sameFingerprint("", ""), "two missing fingerprints are not the same certificate")
        XCTAssertFalse(TLS.sameFingerprint("sha256:", "sha256:"))
    }

    func testTheFingerprintIsSHA256OfTheCertificateBytes() {
        // SHA-256 of the three bytes "abc" (FIPS 180-2, appendix B.1).
        XCTAssertEqual(
            TLS.fingerprint(ofCertificate: Array("abc".utf8)),
            "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
#endif
