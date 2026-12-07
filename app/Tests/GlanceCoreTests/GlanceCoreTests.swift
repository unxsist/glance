import Foundation
import XCTest

@testable import GlanceCore

final class SerialPortsTests: XCTestCase {
    func testListsCalloutDevicesWithBoardsFirst() throws {
        let dir = try makeTempDirectory()
        for name in ["cu.Bluetooth-Incoming-Port", "cu.usbserial-1420", "tty.usbserial-1420", "cu.wchusbserial14230", "null"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: nil)
        }

        let ports = SerialPorts.list(devDirectory: dir.path)

        XCTAssertEqual(ports.map(\.name), ["usbserial-1420", "wchusbserial14230", "Bluetooth-Incoming-Port"])
        XCTAssertEqual(ports.map(\.likelyBoard), [true, true, false])
        XCTAssertEqual(ports.first?.path, dir.appendingPathComponent("cu.usbserial-1420").path)
    }

    func testMissingDirectoryGivesNoPorts() {
        XCTAssertEqual(SerialPorts.list(devDirectory: "/nonexistent-glance-dev"), [])
    }
}

final class OpenCodeDiscoveryTests: XCTestCase {
    func testPrefersXDGStateHomeOverHome() throws {
        let home = try makeTempDirectory()
        let state = try makeTempDirectory()
        try write(#"{"url":"http://127.0.0.1:1","password":"home"}"#, to: home.appendingPathComponent(".local/state/opencode/service.json"))
        try write(#"{"url":"http://127.0.0.1:2","password":"xdg"}"#, to: state.appendingPathComponent("opencode/service.json"))

        let service = OpenCodeDiscovery.discover(environment: ["XDG_STATE_HOME": state.path], home: home)

        XCTAssertEqual(service?.password, "xdg")
    }

    func testReadsFullRegistrationAndIgnoresUnknownFields() throws {
        let home = try makeTempDirectory()
        try write(
            #"{"id":"svc_1","version":"2.4.5","url":"http://127.0.0.1:49374","pid":4242,"password":"s3cret","future":true}"#,
            to: home.appendingPathComponent(".local/state/opencode/service.json")
        )

        let service = OpenCodeDiscovery.discover(environment: [:], home: home)

        XCTAssertEqual(service, OpenCodeService(url: "http://127.0.0.1:49374", password: "s3cret", version: "2.4.5", pid: 4242, id: "svc_1"))
    }

    func testNoFileMeansNoService() throws {
        XCTAssertNil(OpenCodeDiscovery.discover(environment: [:], home: try makeTempDirectory()))
    }
}

final class OpenCodeClientTests: XCTestCase {
    func testRequestCarriesBasicAuthAndQuery() throws {
        let client = OpenCodeClient(baseURL: URL(string: "http://127.0.0.1:49374")!, password: "pw")

        let request = try client.request("/api/session", query: [URLQueryItem(name: "limit", value: "5")])

        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:49374/api/session?limit=5")
        // base64("opencode:pw")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic b3BlbmNvZGU6cHc=")
    }

    func testTrailingSlashInBaseURLDoesNotDoubleUp() throws {
        let client = OpenCodeClient(baseURL: URL(string: "http://host:4096/")!, password: nil)

        let request = try client.request("/api/info")

        XCTAssertEqual(request.url?.absoluteString, "http://host:4096/api/info")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testRejectsServiceWithoutUsableURL() {
        XCTAssertThrowsError(try OpenCodeClient(service: OpenCodeService(url: "not a url")))
    }

    func testDecodesSessionListFromSpecShape() throws {
        let json = #"""
        {"data":[{"id":"ses_1","projectID":"prj_1","agent":"build",
          "model":{"id":"claude-fable-5-2","providerID":"anthropic"},
          "cost":1.25,"tokens":{"input":1000,"output":200,"reasoning":50,"cache":{"read":3000,"write":10}},
          "time":{"created":1,"updated":2},"title":"Fix the flasher",
          "location":{"directory":"/home/me/code/glance"},"metadata":{"anything":1}}],
         "cursor":{"previous":null,"next":null}}
        """#

        let sessions = try JSONDecoder().decode(DataEnvelope<[SessionInfo]>.self, from: Data(json.utf8)).data

        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].projectName, "glance")
        XCTAssertEqual(sessions[0].displayTitle, "Fix the flasher")
        XCTAssertEqual(sessions[0].tokens?.total, 4260)
        XCTAssertNil(sessions[0].outcome)
    }

    func testDecodesMinimalSessionAndActiveMap() throws {
        let minimal = #"{"id":"ses_2","projectID":"p","cost":0,"tokens":{"input":0,"output":0,"reasoning":0,"cache":{"read":0,"write":0}},"time":{"created":1,"updated":1},"location":{"directory":"/"}}"#
        let session = try JSONDecoder().decode(SessionInfo.self, from: Data(minimal.utf8))
        XCTAssertEqual(session.displayTitle, "ses_2")

        let active = try JSONDecoder().decode(
            DataEnvelope<[String: ActiveState]>.self,
            from: Data(#"{"data":{"ses_2":{"type":"running"}}}"#.utf8)
        ).data
        XCTAssertEqual(Set(active.keys), ["ses_2"])
    }
}

final class FormatTests: XCTestCase {
    func testTokens() {
        XCTAssertEqual(Format.tokens(0), "0")
        XCTAssertEqual(Format.tokens(999), "999")
        XCTAssertEqual(Format.tokens(1_000), "1k")
        XCTAssertEqual(Format.tokens(12_340), "12.3k")
        XCTAssertEqual(Format.tokens(999_949), "999.9k")
        XCTAssertEqual(Format.tokens(999_950), "1M")
        XCTAssertEqual(Format.tokens(4_500_000), "4.5M")
    }

    func testCost() {
        XCTAssertEqual(Format.cost(0), "$0.00")
        XCTAssertEqual(Format.cost(1.254), "$1.25")
        XCTAssertEqual(Format.cost(12.54), "$12.5")
        XCTAssertEqual(Format.cost(340.4), "$340")
    }
}

final class DoctorTests: XCTestCase {
    func testReportNamesBoardsAndMissingServer() {
        var snapshot = Snapshot()
        snapshot.ports = [SerialPortInfo(path: "/dev/cu.usbserial-1", name: "usbserial-1", likelyBoard: true)]

        let report = Doctor.report(snapshot, version: "0.0.1")

        XCTAssertTrue(report.contains("[board?] /dev/cu.usbserial-1"))
        XCTAssertTrue(report.contains("no registration file found"))
    }

    func testCaptureReportsUnreachableServer() async throws {
        let home = try makeTempDirectory()
        // Port 9 (discard) on localhost: nothing listens there.
        try write(#"{"url":"http://127.0.0.1:9","password":"x"}"#, to: home.appendingPathComponent(".local/state/opencode/service.json"))

        let snapshot = await Snapshot.capture(environment: [:], home: home, devDirectory: home.path)

        guard case .unreachable(let url, _) = snapshot.openCode else {
            return XCTFail("expected unreachable, got \(snapshot.openCode)")
        }
        XCTAssertEqual(url, "http://127.0.0.1:9")
        XCTAssertEqual(snapshot.sessions, [])
    }
}

// MARK: - Helpers

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("glance-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}
