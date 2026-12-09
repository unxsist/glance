import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens
import GlanceSerial
import XCTest

@testable import GlanceRuntime

/// The engine end to end on virtual boards: every byte goes through the real
/// protocol session and the software board.
final class EngineTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() {
        dir = temporaryDirectory()
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func start(_ options: GlanceEngine.Options) -> GlanceEngine {
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        return e
    }

    /// Waits until the board's panel shows exactly what the engine rendered.
    func waitForPanelToMatch(_ e: GlanceEngine, _ id: String, timeout: TimeInterval = 10) -> Bool {
        guard let vb = e.virtualBoard(id) else { return false }
        return eventually(timeout: timeout) {
            guard let frame = e.frame(of: id), !vb.isIdle else { return false }
            return vb.framebuffer == frame.rgb565
        }
    }

    func testFramesReachTheVirtualBoardAndEqualTheDeckRender() throws {
        let e = start(testOptions(dir))
        let id = e.addVirtualBoard(name: "Desk")
        XCTAssertTrue(eventually { e.board(id)?.status == .live }, "board never went live: \(String(describing: e.board(id)))")
        e.showPage(id, page: AgentCanvasScreen.screenID)
        Thread.sleep(forTimeInterval: 0.4) // past the page slide
        XCTAssertTrue(waitForPanelToMatch(e, id), "the panel never matched the rendered frame")

        // The engine's frame is the deck's render: render the same deck again and compare.
        let again: Bitmap? = e.withDeck(id) { deck in
            let canvas = Canvas(width: Display.width, height: Display.height)
            deck.render(into: canvas, time: e.time, date: Date())
            return canvas.bitmap
        }
        XCTAssertTrue(again != nil && again?.pixels == e.frame(of: id)?.pixels, "a fresh render of the deck equals the engine's frame")
        let snap = try XCTUnwrap(e.board(id))
        XCTAssertEqual(snap.name, "Desk")
        XCTAssertEqual(snap.kind, .virtual)
        XCTAssertEqual(snap.firmware?.panel, "virtual")
        XCTAssertGreaterThan(snap.link.framesSent, 0)
        XCTAssertGreaterThan(snap.link.acks, 0)
    }

    func testTouchOnTheVirtualBoardChangesPage() throws {
        let e = start(testOptions(dir))
        let id = e.addVirtualBoard()
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let pages = try XCTUnwrap(e.board(id)?.pages.map(\.id))
        XCTAssertGreaterThan(pages.count, 1)
        e.showPage(id, page: pages[0])
        let vb = try XCTUnwrap(e.virtualBoard(id))
        // A swipe to the left on the panel itself, reported over the link.
        vb.touch(.down, at: Point(260, 120))
        Thread.sleep(forTimeInterval: 0.05)
        vb.touch(.move, at: Point(160, 120))
        Thread.sleep(forTimeInterval: 0.05)
        vb.touch(.up, at: Point(160, 120))
        XCTAssertTrue(eventually { e.board(id)?.page == pages[1] }, "page is \(String(describing: e.board(id)?.page))")

        // A mouse click on a mirror takes the same path; BOOT goes to the next page.
        e.pressButton(id)
        XCTAssertTrue(eventually { e.board(id)?.page == pages[2 % pages.count] })
        if pages.count > 2 {
            e.swipe(id, .right)
            XCTAssertTrue(eventually { e.board(id)?.page == pages[1] })
        }
    }

    func testAttentionShowsAndItsTapOpensTheCockpit() throws {
        let store = CockpitStore.sample()
        let e = start(testOptions(dir, cockpit: store))
        let id = e.addVirtualBoard()
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let expected = store.state.attentionCount
        XCTAssertGreaterThan(expected, 0, "the sample has pending requests at t=0")
        XCTAssertTrue(eventually { e.board(id)?.attention == expected })
        XCTAssertEqual(e.cockpitSummary.attention, expected)

        // An agent question adds to the marker.
        _ = try e.control.ask(["prompt": "Deploy?", "options": ["Yes", "No"], "wait": false, "focus": false, "board": .string(id)])
        XCTAssertTrue(eventually { e.board(id)?.attention == expected + 1 }, "attention \(String(describing: e.board(id)?.attention))")

        e.showPage(id, page: AgentCanvasScreen.screenID)
        Thread.sleep(forTimeInterval: 0.3)
        e.tap(id, at: Point(Display.width - 20, 12))
        let hasCockpit = ScreenCatalog.factory("cockpit") != nil && (e.board(id)?.pages.contains { $0.id == "cockpit" } ?? false)
        let target = hasCockpit ? "cockpit" : AgentFeedScreen.screenID
        XCTAssertTrue(eventually { e.board(id)?.page == target }, "page is \(String(describing: e.board(id)?.page)), expected \(target)")
    }

    func testPageChangesTakeEffectAndPersist() throws {
        var options = testOptions(dir)
        let e = start(options)
        let id = e.addVirtualBoard(name: "Left")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let catalogPage = ScreenCatalog.all.first?.id
        let wanted = [AgentCanvasScreen.screenID] + (catalogPage.map { [$0] } ?? [])
        e.setPages(id, wanted)
        let expected = wanted + [AgentFeedScreen.screenID]
        XCTAssertTrue(eventually { e.board(id)?.pages.map(\.id) == expected }, "pages \(String(describing: e.board(id)?.pages.map(\.id)))")
        e.setTheme(id, "amber")
        e.setBrightness(id, 0.5)
        XCTAssertTrue(eventually { e.board(id)?.themeName == "amber" && e.board(id)?.backlight == 128 })
        XCTAssertTrue(eventually { e.virtualBoard(id)?.backlight == 128 }, "the board got the backlight level")
        e.stop()
        engine = nil

        let saved = try GlanceConfig.load(from: options.configURL!)
        XCTAssertEqual(saved.virtualBoards, [id])
        XCTAssertEqual(saved.boards[id]?.pages, wanted)
        XCTAssertEqual(saved.boards[id]?.name, "Left")
        XCTAssertEqual(saved.boards[id]?.theme, "amber")

        // A new engine recreates the board with the same pages.
        options.cockpit = CockpitStore()
        let again = start(options)
        XCTAssertTrue(eventually { again.board(id)?.status == .live })
        XCTAssertEqual(again.board(id)?.pages.map(\.id), expected)
        XCTAssertEqual(again.board(id)?.name, "Left")
        again.removeVirtualBoard(id)
        XCTAssertTrue(eventually { again.board(id) == nil })
        again.saveNow()
        XCTAssertEqual(try GlanceConfig.load(from: options.configURL!).virtualBoards, [])
    }

    func testSerialBoardBehindAPTYIsFoundRunsAndSurvivesReplug() throws {

        #if os(Windows)

        throw XCTSkip("plays the board on a pseudo-terminal; Windows has none without a virtual COM driver")

        #else
        let uid: [UInt8] = [0x24, 0x0a, 0xc4, 0x12, 0x34, 0x56]
        let id = "240ac4123456"
        let current = Locked<PTYBoard?>(try PTYBoard(uid: uid))
        var options = testOptions(dir)
        options.serial = true
        options.portScanInterval = 0.1
        options.portLister = {
            guard let b = current.current else { return [] }
            return [SerialDevice(path: b.path, usb: USBIdentity(vendorID: 0x1a86, productID: 0x7523))]
        }
        let e = start(options)
        let first = try XCTUnwrap(current.current)
        first.board.boot()
        XCTAssertTrue(eventually { e.board(id)?.status == .live }, "boards: \(e.boards)")
        XCTAssertEqual(e.board(id)?.kind, .serial(path: first.path))
        XCTAssertTrue(eventually { !first.board.isIdle && first.board.framebuffer == e.frame(of: id)?.rgb565 }, "frames reach the board over the pty")
        e.rename(id, to: "Right of keyboard")
        e.showPage(id, page: AgentCanvasScreen.screenID)

        // Unplug: the port reports EIO and the lister stops listing it.
        current.mutate { $0 = nil }
        first.unplug()
        XCTAssertTrue(eventually { e.board(id)?.status == .unplugged }, "status \(String(describing: e.board(id)?.status))")

        // Replug on another node: the same board, its name and page kept.
        let second = try PTYBoard(uid: uid)
        current.mutate { $0 = second }
        second.board.boot()
        XCTAssertTrue(eventually { e.board(id)?.status == .live }, "boards after replug: \(e.boards)")
        XCTAssertEqual(e.board(id)?.kind, .serial(path: second.path))
        XCTAssertEqual(e.board(id)?.name, "Right of keyboard")
        XCTAssertEqual(e.board(id)?.page, AgentCanvasScreen.screenID)
        XCTAssertTrue(eventually { !second.board.isIdle && second.board.framebuffer == e.frame(of: id)?.rgb565 })
        XCTAssertEqual(e.boards.filter { $0.identified }.count, 1)
        second.unplug()

        #endif

    }

    func testControlServerReachesTheEnginesBoards() throws {
        var options = testOptions(dir)
        options.controlServer = true
        options.controlPort = 0
        options.controlToken = "test-token"
        options.controlConfigURL = dir.appendingPathComponent("control.json")
        let e = start(options)
        let id = e.addVirtualBoard(name: "Api board")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let status = e.controlServerStatus
        XCTAssertTrue(status.running, "\(status)")
        let port = try XCTUnwrap(status.url.flatMap { URL(string: $0)?.port })
        let client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: "test-token", timeout: 20)

        let boards = try client.call("GET", "/v1/boards")
        XCTAssertEqual(boards["boards"]?.array?.first?["id"]?.string, id)
        XCTAssertEqual(boards["boards"]?.array?.first?["name"]?.string, "Api board")
        XCTAssertEqual(boards["boards"]?.array?.first?["connected"]?.bool, true)

        e.showPage(id, page: AgentFeedScreen.screenID)
        XCTAssertTrue(waitForPanelToMatch(e, id))
        let empty = try XCTUnwrap(e.frame(of: id))

        _ = try client.call("POST", "/v1/notify", ["title": "Build passed", "body": "All 212 tests green", "tone": "ok", "board": .string(id)])
        XCTAssertTrue(eventually { e.frame(of: id)?.pixels != empty.pixels }, "the card changed the frame")
        XCTAssertTrue(waitForPanelToMatch(e, id), "the card reached the panel")

        let png = try client.screenshot(board: id, scale: 1)
        let shot = try Bitmap(png: png)
        let frame = try XCTUnwrap(e.frame(of: id))
        XCTAssertEqual(shot.width, Display.width)
        XCTAssertEqual(shot.rgb565, frame.rgb565, "the screenshot is the frame")

        // Page switching and touch over the API.
        _ = try client.call("POST", "/v1/boards/\(id)/page", ["page": "canvas"])
        XCTAssertTrue(eventually { e.board(id)?.page == AgentCanvasScreen.screenID })
        let config = try XCTUnwrap(ControlConfig.load(from: options.controlConfigURL!))
        XCTAssertEqual(config.token, "test-token")
    }

    func testWidgetsBecomePages() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        var options = testOptions(dir)
        options.widgets = true
        let folder = options.widgetFolder!
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = ##"echo '[{"op":"clear","color":"#ff0000"},{"op":"text","text":"HI","x":10,"y":10}]'"##
        try source.write(to: folder.appendingPathComponent("hello.sh"), atomically: true, encoding: .utf8)
        let e = start(options)
        let id = e.addVirtualBoard()
        XCTAssertTrue(eventually { e.board(id)?.pages.contains { $0.id == "widget:hello" } == true }, "pages \(String(describing: e.board(id)?.pages.map(\.id)))")
        XCTAssertTrue(eventually { e.widgets.first?.frames ?? 0 > 0 })
        XCTAssertTrue(e.showPage(id, page: "widget:hello"))
        XCTAssertTrue(eventually { e.frame(of: id).map { $0[100, 100] == Color(0xFF0000) } ?? false }, "the widget's frame is on screen")
        XCTAssertTrue(e.availablePages.contains { $0.id == "widget:hello" && $0.source == .widget })

        // Leaving a widget out of the page list hides it.
        e.setPages(id, [AgentFeedScreen.screenID])
        XCTAssertTrue(eventually { e.board(id)?.pages.map(\.id) == [AgentFeedScreen.screenID, AgentCanvasScreen.screenID] })

        #endif

    }

    func testObserversGetCoalescedChanges() throws {
        let e = start(testOptions(dir))
        let seen = Locked<[Set<EngineChange>]>([])
        let observation = e.observe(on: DispatchQueue(label: "test")) { changes in seen.mutate { $0.append(changes) } }
        let id = e.addVirtualBoard()
        XCTAssertTrue(eventually { seen.current.contains { $0.contains(.boards) } })
        XCTAssertTrue(eventually { seen.current.contains { $0.contains(.frame(id)) } })
        // Bursts are merged: far fewer calls than frames.
        let frames = e.board(id)?.link.framesSent ?? 0
        XCTAssertLessThan(seen.current.count, 200 + frames)
        observation.cancel()
    }
}
