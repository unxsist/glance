import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol
import XCTest

@testable import GlanceRuntime

/// JPEG video through the control API, board-pixel screenshots, and the
/// faster-line setting, on the engine with virtual boards.
final class LinkFeatureTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() { dir = temporaryDirectory() }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func start(_ options: GlanceEngine.Options) -> GlanceEngine {
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        return e
    }

    /// A moving photograph-like picture as packed RGB.
    private func frame(_ i: Int) -> (rgb: Data, bitmap: Bitmap) {
        var rgb = Data(count: 320 * 240 * 3)
        let b = Bitmap(width: 320, height: 240)
        for y in 0..<240 {
            for x in 0..<320 {
                let fx = Double(x + i * 4), fy = Double(y)
                let r = UInt8(128 + 100 * sin(fx / 19 + fy / 37)), g = UInt8(120 + 90 * cos(fx / 29 - fy / 13))
                let bl = UInt8(110 + 100 * sin((fx + fy) / 50) + Double((x * 7 + y * 13) % 9))
                let o = (y * 320 + x) * 3
                rgb[o] = r; rgb[o + 1] = g; rgb[o + 2] = bl
                b.pixels[y * 320 + x] = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(bl) << 8 | 0xFF
            }
        }
        return (rgb, b)
    }

    func testVideoFramesReachTheBoardAsJPEGAndPauseWhenAway() throws {
        var options = testOptions(dir)
        options.controlServer = true
        options.controlPort = 0
        options.controlToken = "t"
        let e = start(options)
        let id = e.addVirtualBoard(name: "Video")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let port = try XCTUnwrap(e.controlServerStatus.url.flatMap { URL(string: $0)?.port })
        let client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: "t", timeout: 20)
        func post(_ rgb: Data, focus: Bool = false) throws -> JSONValue {
            let r = try client.http.send("POST", "/v1/boards/\(id)/video/frame?w=320&h=240&format=rgb24\(focus ? "&focus=1" : "")",
                                         headers: ["Authorization": "Bearer t"], body: rgb, timeout: 10)
            XCTAssertEqual(r.status, 200, String(decoding: r.body, as: UTF8.self))
            return r.json ?? [:]
        }

        var last = frame(0)
        var status = try post(last.rgb, focus: true)
        XCTAssertEqual(status["visible"]?.bool, true)
        for i in 1..<10 {
            last = frame(i)
            status = try post(last.rgb)
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(status["frames"]?.int, 10)
        // The board shows the last frame, through JPEG: close, not exact.
        var shown: Bitmap?
        XCTAssertTrue(eventually(timeout: 5) {
            guard let r = try? client.raw("GET", "/v1/boards/\(id)/screenshot?from=board"), r.status == 200,
                  let b = try? Bitmap(png: r.body) else { return false }
            shown = b
            return psnr(b, last.bitmap) > 28
        }, "board never showed the last frame: \(shown.map { psnr($0, last.bitmap) } ?? 0) dB")
        let board = try XCTUnwrap(e.virtualBoard(id))
        XCTAssertNotEqual(board.framebuffer, Pixels.rgb565(last.bitmap), "lossy: JPEG was used")
        XCTAssertNotNil(status["linkFPS"]?.double, "a live board reports its link rate")

        // Bad requests.
        let bad = try client.http.send("POST", "/v1/boards/\(id)/video/frame?w=320&h=240", headers: ["Authorization": "Bearer t"], body: Data(count: 10), timeout: 5)
        XCTAssertEqual(bad.status, 400)

        // Swiped away: the status says so, so a client pauses.
        _ = try client.call("POST", "/v1/boards/\(id)/page", ["page": "feed"])
        XCTAssertEqual(try client.call("GET", "/v1/boards/\(id)/video")["visible"]?.bool, false)
        _ = try client.call("POST", "/v1/boards/\(id)/page", ["page": "canvas"])
        XCTAssertEqual(try client.call("GET", "/v1/boards/\(id)/video")["visible"]?.bool, true)

        // Stop: the canvas shows its own content again.
        _ = try client.call("DELETE", "/v1/boards/\(id)/video")
        XCTAssertEqual(try client.call("GET", "/v1/boards/\(id)/video")["frames"]?.int, 0)
    }

    func testFasterLineSetting() throws {
        XCTAssertTrue(LinkSettings().fasterLine, "on unless the config turns it off")
        try Data(#"{"link": {"fasterLine": true}}"#.utf8).write(to: dir.appendingPathComponent("config.json"))
        let e = start(testOptions(dir))
        XCTAssertEqual(e.configuration.link.fasterLine, true)
        XCTAssertEqual(e.configuration.link.jpeg, true)
        let id = e.addVirtualBoard(name: "Fast")
        XCTAssertTrue(eventually { e.board(id)?.status == .live })
        let board = try XCTUnwrap(e.virtualBoard(id))
        XCTAssertTrue(eventually { board.baudRate == 2_000_000 }, "virtual board at \(board.baudRate)")
        e.showPage(id, page: AgentCanvasScreen.screenID)
        XCTAssertTrue(eventually { e.frame(of: id).map { board.framebuffer == Pixels.rgb565($0) } ?? false }, "frames flow at the new rate")
    }

    func testLinkSettingsRoundTrip() {
        var c = GlanceConfig()
        XCTAssertNil(c.json["link"], "defaults are not written")
        c.link.fasterLine = true
        c.link.jpeg = false
        let back = GlanceConfig(json: c.json)
        XCTAssertEqual(back.link, c.link)
        XCTAssertNil(back.extra["link"])
        // DEFLATE565 is on unless the config turns it off.
        XCTAssertTrue(LinkSettings().deflate)
        XCTAssertTrue(back.link.deflate)
        c.link.deflate = false
        XCTAssertEqual(c.json["link"]?["deflate"]?.bool, false)
        XCTAssertFalse(GlanceConfig(json: c.json).link.deflate)
    }

    /// `link.deflate` reaches the session. A virtual board that stops
    /// taking DEFLATE565 after the handshake counts every such DRAW as bad:
    /// with the setting off none arrives and the next page is shown, with
    /// the default they do arrive.
    func testDeflateSetting() throws {
        func badDraws(config: String, folder: String) throws -> Int {
            engine?.stop()
            let home = dir.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try Data(config.utf8).write(to: home.appendingPathComponent("config.json"))
            let e = start(testOptions(home))
            let id = e.addVirtualBoard(name: "Board")
            XCTAssertTrue(eventually { e.board(id)?.status == .live })
            let board = try XCTUnwrap(e.virtualBoard(id))
            XCTAssertTrue(eventually { e.frame(of: id).map { board.framebuffer == Pixels.rgb565($0) } ?? false })
            XCTAssertEqual(board.stats.badDraws, 0)
            let before = board.framebuffer
            board.supportsDeflate = false
            e.showPage(id, page: AgentCanvasScreen.screenID)
            // Until the new page is on the board, or a DRAW was refused.
            XCTAssertTrue(eventually(timeout: 5) {
                board.stats.badDraws > 0 || (board.framebuffer != before && e.frame(of: id).map { board.framebuffer == Pixels.rgb565($0) } ?? false)
            }, "the page never changed")
            return board.stats.badDraws
        }
        XCTAssertEqual(try badDraws(config: #"{"link": {"deflate": false}}"#, folder: "off"), 0, "RLE565 only")
        XCTAssertEqual(engine?.configuration.link.deflate, false)
        XCTAssertGreaterThan(try badDraws(config: "{}", folder: "on"), 0, "DEFLATE565 by default")
    }
}

private func psnr(_ a: Bitmap, _ b: Bitmap) -> Double {
    var sum = 0.0
    for i in a.pixels.indices {
        for s in [24, 16, 8] as [UInt32] {
            let d = Double(Int((a.pixels[i] >> s) & 0xFF) - Int((b.pixels[i] >> s) & 0xFF))
            sum += d * d
        }
    }
    let mse = sum / Double(a.pixels.count * 3)
    return mse == 0 ? 99 : 10 * log10(255 * 255 / mse)
}
