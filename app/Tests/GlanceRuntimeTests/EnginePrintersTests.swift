import Foundation
import GlanceControl
import GlanceCore
import GlancePrinters
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// Printers in the engine: the list in the configuration file, the control
/// API, and the printer page on a board. No printer exists here; the one
/// in these tests has an address on this computer where nothing listens.
final class EnginePrintersTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() {
        dir = temporaryDirectory("glance-printers")
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func start() -> GlanceEngine {
        let e = GlanceEngine(options: testOptions(dir))
        e.start()
        engine = e
        return e
    }

    let pin = "sha256:" + String(repeating: "ab", count: 32)

    /// A printer whose access code is in a file in the test's folder.
    func printer(_ name: String = "X1C") throws -> PrinterSettings {
        let reference = try PrinterFiles.storeCode("12345678", at: dir.appendingPathComponent("printers/\(PrinterSettings.slug(name)).code"))
        var p = PrinterSettings(name: name, host: "127.0.0.1", serial: "01S00A000000000", accessCode: reference, pin: pin)
        // A port nothing listens on.
        p.port = 1
        return p
    }

    /// The configuration file as it is on disk (the engine writes a moment
    /// after a change; this does not wait for that).
    func saved() throws -> JSONValue {
        engine?.saveNow()
        return try JSONValue.parse(Data(contentsOf: dir.appendingPathComponent("config.json")))
    }

    func send(_ e: GlanceEngine, _ method: String, _ path: String, _ body: JSONValue? = nil, authorized: Bool = true) -> (status: Int, json: JSONValue) {
        let routes = e.printerRoutes(then: { _, _ in HTTPResponse.error(404, "next") })
        let response = routes(HTTPRequest(method: method, path: path, body: body.map { Data($0.serialized().utf8) } ?? Data()), authorized)
        return (response?.status ?? -1, (try? JSONValue.parse(response?.body ?? Data())) ?? .null)
    }

    func testPrintersAreKeptInTheConfigurationWithoutTheirCode() throws {
        let e = start()
        XCTAssertEqual(e.printerStatuses, [])
        e.setPrinter(try printer())
        XCTAssertEqual(e.printerStatuses.map(\.name), ["X1C"])

        let file = try saved()
        let entry = try XCTUnwrap(file["printers"]?.array?.first)
        XCTAssertEqual(entry["host"]?.string, "127.0.0.1")
        XCTAssertEqual(entry["serial"]?.string, "01S00A000000000")
        XCTAssertEqual(entry["pin"]?.string, pin)
        XCTAssertEqual(entry["accessCode"]?.string?.hasPrefix("${file:"), true)
        XCTAssertFalse(try String(contentsOf: dir.appendingPathComponent("config.json"), encoding: .utf8).contains("12345678"))

        // The same name replaces; another name adds.
        var moved = try printer()
        moved.host = "localhost"
        e.setPrinter(moved)
        e.setPrinter(try printer("P1S"))
        XCTAssertEqual(try saved()["printers"]?.array?.map { $0["host"]?.string }, ["localhost", "127.0.0.1"])

        // A new engine on the same folder has them, and the page reads them.
        e.stop()
        let again = start()
        XCTAssertEqual(again.printerStatuses.map(\.name), ["X1C", "P1S"])
        XCTAssertEqual(ExtrasServices.printers.printers().map(\.name), ["X1C", "P1S"])

        XCTAssertTrue(again.removePrinter("x1c"))
        XCTAssertFalse(again.removePrinter("x1c"))
        XCTAssertTrue(again.removePrinter("p1s"))
        XCTAssertNil(try saved()["printers"], "an empty list leaves no key behind")
        XCTAssertEqual(again.printerStatuses, [])
    }

    func testAPrinterNobodyAnswersForIsShownOffline() throws {

        #if os(Windows)

        throw XCTSkip("printer TLS is not implemented on Windows yet (it would use SChannel)")

        #else
        let e = start()
        e.setPrinter(try printer())
        XCTAssertTrue(eventually { e.printerStatuses.first?.link == .offline(.unreachable) }, "\(e.printerStatuses)")
        let (status, json) = send(e, "GET", "/v1/printers")
        XCTAssertEqual(status, 200)
        let p = try XCTUnwrap(json["printers"]?.array?.first)
        XCTAssertEqual(p["id"]?.string, "x1c")
        XCTAssertEqual(p["link"]?.string, "offline")
        XCTAssertEqual(p["fault"]?.string, "unreachable")
        XCTAssertEqual(p["phase"]?.string, "unknown")
        XCTAssertEqual(p["connections"]?.int, 0)
        XCTAssertNotNil(p["lastFault"]?.string)
        XCTAssertEqual(p["accessCodeFound"]?.bool, true)
        XCTAssertFalse(json.serialized().contains("12345678"), "the API never shows the code")

        #endif

    }

    func testTheAPIAddsListsAndRemoves() throws {
        let e = start()
        XCTAssertEqual(send(e, "GET", "/v1/printers", authorized: false).status, 401)
        XCTAssertEqual(send(e, "POST", "/v1/printers", try printer().json, authorized: false).status, 401)
        XCTAssertEqual(send(e, "GET", "/v1/boards").json["error"]?.string, "next", "other paths are not this route's")
        XCTAssertEqual(send(e, "GET", "/v1/printers").json["printers"]?.array?.count, 0)

        let added = send(e, "POST", "/v1/printers", try printer().json)
        XCTAssertEqual(added.status, 200)
        XCTAssertEqual(added.json["printers"]?.array?.first?["name"]?.string, "X1C")
        XCTAssertEqual(added.json["printers"]?.array?.first?["port"]?.int, 1)
        XCTAssertEqual(added.json["printers"]?.array?.first?["pin"]?.string, pin)
        XCTAssertEqual(try saved()["printers"]?.array?.count, 1)

        let report = send(e, "GET", "/v1/printers/x1c/report")
        XCTAssertEqual(report.status, 200)
        XCTAssertEqual(report.json["print"], .object([:]), "nothing heard yet")
        XCTAssertEqual(send(e, "GET", "/v1/printers/nobody/report").status, 404)
        XCTAssertEqual(send(e, "PUT", "/v1/printers").status, 404)

        XCTAssertEqual(send(e, "DELETE", "/v1/printers/nobody").status, 404)
        XCTAssertEqual(send(e, "DELETE", "/v1/printers/x1c").json["removed"]?.string, "x1c")
        XCTAssertEqual(send(e, "GET", "/v1/printers").json["printers"]?.array?.count, 0)
    }

    func testTheAPIRefusesTheCodeItselfAndAPrinterWithoutAPin() throws {
        let e = start()
        var plain = try printer()
        plain.accessCode = "12345678"
        let refused = send(e, "POST", "/v1/printers", plain.json)
        XCTAssertEqual(refused.status, 400)
        XCTAssertEqual(refused.json["error"]?.string?.contains("${file:path}"), true)
        XCTAssertEqual(e.printerStatuses, [])
        XCTAssertFalse(try saved().serialized().contains("12345678"))

        var unpinned = try printer()
        unpinned.pin = nil
        XCTAssertEqual(send(e, "POST", "/v1/printers", unpinned.json).status, 400)
        unpinned.pin = "sha256:abc"
        XCTAssertEqual(send(e, "POST", "/v1/printers", unpinned.json).status, 400)

        var other = try printer()
        other.kind = "klipper"
        XCTAssertEqual(send(e, "POST", "/v1/printers", other.json).status, 400)
        XCTAssertEqual(send(e, "POST", "/v1/printers", ["name": "X1C"]).status, 400)
        XCTAssertEqual(send(e, "POST", "/v1/printers", .string("x")).status, 400)
        XCTAssertEqual(e.printerStatuses, [])
    }

    func testShowPutsThePageOnABoardOnceAndSwitchesToIt() throws {
        let e = start()
        XCTAssertEqual(send(e, "POST", "/v1/printers/show", authorized: false).status, 401)
        XCTAssertEqual(send(e, "POST", "/v1/printers/show").status, 404, "no board yet")
        let id = e.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let before = try XCTUnwrap(e.board(id)).pages.map(\.id)
        XCTAssertFalse(before.contains("printer"))

        let first = send(e, "POST", "/v1/printers/show")
        XCTAssertEqual(first.status, 200)
        let answer = first.json
        XCTAssertEqual(answer["board"]?.string, id)
        XCTAssertEqual(answer["added"]?.bool, true)
        XCTAssertTrue(eventually { e.board(id)?.page == "printer" })
        // Every page it had is still there, in the same order.
        let after = try XCTUnwrap(e.board(id)).pages.map(\.id)
        XCTAssertEqual(after.filter { $0 != "printer" }, before)

        // By name, and a second time changes nothing.
        e.showPage(id, page: before[0])
        let second = send(e, "POST", "/v1/printers/show", ["board": "desk"]).json
        XCTAssertEqual(second["added"]?.bool, false)
        XCTAssertTrue(eventually { e.board(id)?.page == "printer" })
        XCTAssertEqual(try XCTUnwrap(e.board(id)).pages.map(\.id), after)
        XCTAssertEqual(send(e, "POST", "/v1/printers/show", ["board": "nowhere"]).status, 404)
    }

    func testThePrinterPageOnABoardShowsTheEnginesPrinters() throws {

        #if os(Windows)

        throw XCTSkip("printer TLS is not implemented on Windows yet (it would use SChannel)")

        #else
        let e = start()
        let id = e.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        e.setPages(id, ["clock", "printer"])
        XCTAssertTrue(eventually { e.showPage(id, page: "printer") })
        Thread.sleep(forTimeInterval: 0.6)  // past the page slide
        let setup = try XCTUnwrap(e.frame(of: id)).pixels

        e.setPrinter(try printer())
        XCTAssertTrue(eventually { e.printerStatuses.first?.link == .offline(.unreachable) })
        XCTAssertTrue(eventually { e.frame(of: id)?.pixels != setup }, "the page went from the setup hint to the printer")
        let offline = try XCTUnwrap(e.frame(of: id)).pixels

        e.removePrinter("x1c")
        XCTAssertTrue(eventually { e.frame(of: id)?.pixels == setup }, "and back")
        XCTAssertNotEqual(offline, setup)

        #endif

    }
}
