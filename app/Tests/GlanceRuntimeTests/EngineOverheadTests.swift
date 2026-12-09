import Foundation
import GlanceControl
import GlanceCore
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// Records what the engine would have sent to a data service, and answers
/// with an empty sky. Nothing in these tests leaves this computer.
final class RecordingOverheadTransport: OverheadTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var asked: [URL] { lock.lock(); defer { lock.unlock() }; return urls }

    private func note(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        urls.append(url)
    }

    func get(_ url: URL, timeout: TimeInterval) async -> OverheadResponse {
        note(url)
        return OverheadResponse(status: 200, body: Data("{\"ac\":[],\"now\":1796774184000}".utf8))
    }
}

/// The overhead page in the engine: the location in the configuration
/// file, the control API that sets and forgets it, and what a board showing
/// the page makes the engine ask. The place is the Statue of Liberty.
final class EngineOverheadTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?
    let transport = RecordingOverheadTransport()

    override func setUp() {
        dir = temporaryDirectory("glance-overhead")
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        ExtrasServices.overhead = NoOverhead()
        try? FileManager.default.removeItem(at: dir)
    }

    func start() -> GlanceEngine {
        var options = testOptions(dir)
        options.overheadTransport = transport
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        return e
    }

    func saved() throws -> JSONValue {
        engine?.saveNow()
        return try JSONValue.parse(Data(contentsOf: dir.appendingPathComponent("config.json")))
    }

    func send(_ e: GlanceEngine, _ method: String, _ path: String, _ body: JSONValue? = nil, authorized: Bool = true) -> (status: Int, json: JSONValue) {
        let routes = e.overheadRoutes(then: { _, _ in HTTPResponse.error(404, "next") })
        let response = routes(HTTPRequest(method: method, path: path, body: body.map { Data($0.serialized().utf8) } ?? Data()), authorized)
        return (response?.status ?? -1, (try? JSONValue.parse(response?.body ?? Data())) ?? .null)
    }

    let liberty: JSONValue = ["latitude": 40.6892, "longitude": -74.0445]

    func testItIsOffUntilALocationIsSet() throws {
        let e = start()
        XCTAssertNil(e.overheadSettings)
        let answer = send(e, "GET", "/v1/overhead")
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.json["configured"]?.bool, false)
        XCTAssertEqual(answer.json["sends"], .null)

        // A board shows the page: it explains itself and asks nobody.
        let id = e.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        XCTAssertFalse(e.board(id)?.pages.map(\.id).contains("overhead") ?? true, "not among the pages a new board gets")
        XCTAssertTrue(e.showOverhead(on: id))
        XCTAssertTrue(eventually { e.board(id)?.page == "overhead" })
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(transport.asked, [])
        XCTAssertNil(try saved()["overhead"])
    }

    func testTheAPISetsChangesAndForgetsTheLocation() throws {
        let e = start()
        // Not without the token.
        XCTAssertEqual(send(e, "GET", "/v1/overhead", authorized: false).status, 401)
        XCTAssertEqual(send(e, "POST", "/v1/overhead", liberty, authorized: false).status, 401)
        XCTAssertNil(e.overheadSettings)
        // Other paths are not this page's.
        XCTAssertEqual(send(e, "GET", "/v1/boards").json["error"]?.string, "next")

        // Settings without a place do not turn it on.
        XCTAssertEqual(send(e, "POST", "/v1/overhead", ["units": "aviation"]).status, 400)
        XCTAssertEqual(send(e, "POST", "/v1/overhead", ["latitude": 95, "longitude": 0]).status, 400)
        XCTAssertNil(e.overheadSettings)

        var answer = send(e, "POST", "/v1/overhead", liberty)
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.json["configured"]?.bool, true)
        XCTAssertEqual(answer.json["rangeNm"]?.int, 25)
        XCTAssertEqual(answer.json["units"]?.string, "metric")
        // The answer says what will leave the computer: the rounded place, to whom, how often.
        let sends = try XCTUnwrap(answer.json["sends"])
        XCTAssertEqual(sends["service"]?.string, "adsb.fi")
        XCTAssertEqual(sends["latitude"]?.string, "40.7")
        XCTAssertEqual(sends["longitude"]?.string, "-74.0")
        XCTAssertEqual(sends["everySeconds"]?.int, 10)
        XCTAssertEqual(e.overheadSettings?.location, GeoPoint(40.6892, -74.0445))

        // The file has the section; the exact place is in it, on this computer only.
        var file = try saved()
        XCTAssertEqual(file["overhead"]?["latitude"]?.double, 40.6892)
        XCTAssertEqual(file["overhead"]?["source"]?.string, "adsb.fi")

        // A change keeps the rest.
        answer = send(e, "POST", "/v1/overhead", ["units": "aviation", "rangeNm": 50, "routes": false])
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(e.overheadSettings?.units, .aviation)
        XCTAssertEqual(e.overheadSettings?.rangeNm, 50)
        XCTAssertEqual(e.overheadSettings?.routes, false)
        XCTAssertEqual(e.overheadSettings?.location, GeoPoint(40.6892, -74.0445))
        XCTAssertEqual(answer.json["sends"]?["radiusNm"]?.int, 55)
        XCTAssertNil(answer.json["sends"]?["routes"])
        // Nonsense changes nothing.
        XCTAssertEqual(send(e, "POST", "/v1/overhead", ["rangeNm": 33]).status, 400)
        XCTAssertEqual(send(e, "POST", "/v1/overhead", ["source": "https://example.com/aircraft"]).status, 400)
        XCTAssertEqual(e.overheadSettings?.rangeNm, 50)
        XCTAssertEqual(e.overheadSettings?.service, .adsbfi)
        XCTAssertEqual(send(e, "PATCH", "/v1/overhead").status, 404)
        XCTAssertEqual(send(e, "GET", "/v1/overhead/else").status, 404)

        answer = send(e, "DELETE", "/v1/overhead")
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.json["configured"]?.bool, false)
        XCTAssertNil(e.overheadSettings)
        file = try saved()
        XCTAssertNil(file["overhead"], "forgetting leaves no location in the file")
        XCTAssertFalse(try String(contentsOf: dir.appendingPathComponent("config.json"), encoding: .utf8).contains("40.68"))
        XCTAssertEqual(transport.asked, [], "no board showed the page, so nothing was asked")
    }

    func testTheLocationComesBackAfterARestartAndUnknownFieldsStay() throws {
        try Data("""
        {"theme":"amber","overhead":{"latitude":40.6892,"longitude":-74.0445,"units":"imperial","rangeNm":10,"later":[1,2]}}
        """.utf8).write(to: dir.appendingPathComponent("config.json"))
        let e = start()
        XCTAssertEqual(e.overheadSettings?.units, .imperial)
        XCTAssertEqual(e.overheadSettings?.rangeNm, 10)
        XCTAssertEqual(send(e, "POST", "/v1/overhead", ["ground": true]).status, 200)
        let file = try saved()
        XCTAssertEqual(file["theme"]?.string, "amber")
        XCTAssertEqual(file["overhead"]?["ground"]?.bool, true)
        XCTAssertEqual(file["overhead"]?["units"]?.string, "imperial")
        XCTAssertEqual(file["overhead"]?["later"]?.array?.count, 2, "a field of a newer version survives")
    }

    /// The whole path: a location is set, a board shows the page, and what
    /// goes out is the rounded place and nothing more precise.
    func testABoardShowingThePageAsksWithTheRoundedPlace() throws {
        let e = start()
        let id = e.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        XCTAssertEqual(send(e, "POST", "/v1/overhead", liberty).status, 200)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(transport.asked, [], "a location alone asks nothing; a page has to be on a board")

        let shown = send(e, "POST", "/v1/overhead/show", ["board": "Desk"])
        XCTAssertEqual(shown.status, 200)
        XCTAssertEqual(shown.json["board"]?.string, id)
        XCTAssertTrue(eventually { e.board(id)?.page == "overhead" })
        XCTAssertTrue(e.board(id)?.pages.map(\.id).contains("overhead") ?? false)
        XCTAssertTrue(eventually { !self.transport.asked.isEmpty })
        // Two seconds of drawing at four frames a second: still the one request.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(transport.asked.map(\.absoluteString), ["https://opendata.adsb.fi/api/v3/lat/40.7/lon/-74.0/dist/30"])
        XCTAssertEqual(send(e, "GET", "/v1/overhead").json["requests"]?.int, 1)

        // Showing it again does not add the page twice.
        XCTAssertEqual(send(e, "POST", "/v1/overhead/show", .object([:])).status, 200)
        XCTAssertEqual(e.board(id)?.pages.map(\.id).filter { $0 == "overhead" }.count, 1)
        XCTAssertEqual(send(e, "POST", "/v1/overhead/show", ["board": "Nowhere"]).status, 404)

        // Forgotten: the page goes back to explaining itself and the asking stops.
        XCTAssertEqual(send(e, "DELETE", "/v1/overhead").status, 200)
        let count = transport.asked.count
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(transport.asked.count, count)
    }

    func testShowWithoutABoardSaysSo() {
        let e = start()
        XCTAssertEqual(send(e, "POST", "/v1/overhead/show").status, 409)
    }
}
