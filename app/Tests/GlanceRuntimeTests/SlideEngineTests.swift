import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol
import XCTest

@testable import GlanceRuntime

/// Page slides scrolled by the board's panel, the `link.slide` switch and
/// the panel clock experiment, on the engine with virtual boards.
final class SlideEngineTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() { dir = temporaryDirectory() }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    /// An engine with one live virtual board that shows its first page.
    private func start(config: String? = nil, options change: ((inout GlanceEngine.Options) -> Void)? = nil) throws -> (GlanceEngine, String, VirtualBoard) {
        if let config { try Data(config.utf8).write(to: dir.appendingPathComponent("config.json")) }
        var options = testOptions(dir)
        change?(&options)
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        let id = e.addVirtualBoard(name: "Slide")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let board = try XCTUnwrap(e.virtualBoard(id))
        XCTAssertTrue(eventually { e.frame(of: id).map { board.displayed == Pixels.rgb565($0) } ?? false })
        XCTAssertGreaterThanOrEqual(e.board(id)?.pages.count ?? 0, 2, "the board has pages to slide between")
        return (e, id, board)
    }

    func testSwipeIsScrolledByThePanel() throws {
        let (e, id, board) = try start()
        let first = try XCTUnwrap(e.board(id)?.page)
        let full = e.board(id)?.link.fullFrames
        e.swipe(id, .left)
        XCTAssertTrue(eventually { e.board(id)?.page != first }, "the swipe changed the page")
        XCTAssertTrue(eventually { e.board(id)?.link.slides == 1 }, "the panel scrolled it: \(String(describing: e.board(id)?.link))")
        XCTAssertGreaterThanOrEqual(e.board(id)?.link.slideSteps ?? 0, 12)
        // Afterwards the board shows the page, unscrolled, and the mirror agrees.
        XCTAssertTrue(eventually { board.scrollOffset == 0 && (e.frame(of: id).map { board.displayed == Pixels.rgb565($0) } ?? false) })
        XCTAssertEqual(e.board(id)?.link.fullFrames, full, "no full repaint was needed")
        XCTAssertEqual(e.board(id)?.link.boardErrors, 0)
        // And back.
        e.swipe(id, .right)
        XCTAssertTrue(eventually { e.board(id)?.page == first })
        XCTAssertTrue(eventually { e.board(id)?.link.slides == 2 })
        XCTAssertTrue(eventually { board.scrollOffset == 0 && (e.frame(of: id).map { board.displayed == Pixels.rgb565($0) } ?? false) })
        // A page asked for by name slides the same way.
        let other = try XCTUnwrap(e.board(id)?.pages.last?.id)
        XCTAssertTrue(e.showPage(id, page: other))
        XCTAssertTrue(eventually { e.board(id)?.link.slides == 3 })
        XCTAssertTrue(eventually { board.scrollOffset == 0 && (e.frame(of: id).map { board.displayed == Pixels.rgb565($0) } ?? false) })
    }

    /// `"link": {"slide": false}` keeps the slide the host renders.
    func testSlideSettingOff() throws {
        let (e, id, board) = try start(config: #"{"link": {"slide": false}}"#)
        XCTAssertFalse(e.configuration.link.slide)
        let first = try XCTUnwrap(e.board(id)?.page)
        e.swipe(id, .left)
        XCTAssertTrue(eventually { e.board(id)?.page != first })
        // The host's own transition takes 0.22 s; then the page is there.
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(eventually { e.frame(of: id).map { board.displayed == Pixels.rgb565($0) } ?? false })
        XCTAssertEqual(e.board(id)?.link.slides, 0)
        XCTAssertEqual(board.scrollOffset, 0)
        XCTAssertEqual(board.stats.scroll, 0)
    }

    /// A board that does not announce SCROLL gets the host's transition.
    func testOlderFirmwareKeepsTheHostsSlide() throws {
        let (e, id, board) = try start()
        // The same board after a reset into older firmware.
        board.supportsScroll = false
        board.reportedFirmware = (0, 4, 0)
        board.boot()
        XCTAssertTrue(eventually { e.board(id)?.firmware?.version == "0.4.0" })
        XCTAssertTrue(eventually { e.frame(of: id).map { board.displayed == Pixels.rgb565($0) } ?? false })
        let first = try XCTUnwrap(e.board(id)?.page)
        e.swipe(id, .left)
        XCTAssertTrue(eventually { e.board(id)?.page != first })
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertTrue(eventually { e.frame(of: id).map { board.displayed == Pixels.rgb565($0) } ?? false })
        XCTAssertEqual(e.board(id)?.link.slides, 0)
    }

    func testSlideSettingRoundTrip() {
        XCTAssertTrue(LinkSettings().slide, "on unless the config turns it off")
        var c = GlanceConfig()
        c.link.slide = false
        XCTAssertEqual(c.json["link"]?["slide"]?.bool, false)
        let back = GlanceConfig(json: c.json)
        XCTAssertEqual(back.link, c.link)
        XCTAssertFalse(back.link.slide)
        XCTAssertTrue(GlanceConfig(json: .object(["link": .object(["deflate": .bool(false)])])).link.slide)
    }

    /// `glancectl panel-clock`: CONFIG key 6 through the control API.
    func testPanelClockRoute() throws {
        let (e, id, board) = try start { options in
            options.controlServer = true
            options.controlPort = 0
            options.controlToken = "t"
        }
        XCTAssertEqual(board.panelClockMHz, 40)
        let port = try XCTUnwrap(e.controlServerStatus.url.flatMap { URL(string: $0)?.port })
        let client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: "t", timeout: 10)
        func post(_ body: String, board name: String, token: String = "t") throws -> (status: Int, json: JSONValue) {
            let r = try client.http.send("POST", "/v1/boards/\(name)/panel-clock",
                                         headers: ["Authorization": "Bearer \(token)", "Content-Type": "application/json"],
                                         body: Data(body.utf8), timeout: 10)
            return (r.status, r.json ?? [:])
        }
        var r = try post(#"{"mhz": 80}"#, board: id)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.json["mhz"]?.int, 80)
        XCTAssertTrue(eventually { board.panelClockMHz == 80 })
        // By its default name too, and back to the default.
        r = try post(#"{"mhz": null}"#, board: "default")
        XCTAssertEqual(r.status, 200)
        XCTAssertTrue(eventually { board.panelClockMHz == 40 })
        XCTAssertEqual(try post(#"{"mhz": 200}"#, board: id).status, 400)
        XCTAssertEqual(try post(#"{"mhz": 80}"#, board: "nosuchboard").status, 404)
        XCTAssertEqual(try post(#"{"mhz": 80}"#, board: id, token: "wrong").status, 401)
        XCTAssertEqual(board.panelClockMHz, 40)
        XCTAssertFalse(e.setPanelClock(id, mhz: 9))
        XCTAssertFalse(e.setPanelClock("nosuchboard", mhz: 80))
        XCTAssertTrue(e.setPanelClock(id, mhz: 60))
        XCTAssertTrue(eventually { board.panelClockMHz == 60 })
    }
}
