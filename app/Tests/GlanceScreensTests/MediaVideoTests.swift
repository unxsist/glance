import Foundation
import GlanceCore
import XCTest

@testable import GlanceScreens

/// JPEG files and video on the media page. Video needs ffmpeg; those tests
/// skip without it.
final class MediaVideoTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-media-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func photo(_ w: Int, _ h: Int) -> Bitmap {
        let b = Bitmap(width: w, height: h)
        for y in 0..<h {
            for x in 0..<w {
                let r = UInt32(128 + 100 * sin(Double(x) / 13)), g = UInt32(y * 255 / h), bl = UInt32((x * y) & 255)
                b.pixels[y * w + x] = r << 24 | g << 16 | bl << 8 | 0xFF
            }
        }
        return b
    }

    private func render(_ screen: MediaScreen, at t: Double) -> Bitmap {
        let deck = Deck(screens: [screen])
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.render(into: canvas, time: t, date: Date(timeIntervalSince1970: 1_796_646_480))
        return canvas.bitmap
    }

    func testJPEGFilesShowAndAreMarkedAsPhotos() throws {
        try Data(JPEGEncoder.jfif(photo(640, 480), quality: 85)).write(to: dir.appendingPathComponent("a.jpg"))
        let screen = MediaScreen(directory: dir, settings: MemoryPageSettings())
        screen.prefetch = false
        XCTAssertEqual(screen.library.files.map(\.lastPathComponent), ["a.jpg"])
        let deck = Deck(screens: [screen])
        func draw(_ t: Double) -> Bitmap {
            let canvas = Canvas(width: Display.width, height: Display.height)
            deck.render(into: canvas, time: t, date: Date(timeIntervalSince1970: 1_796_646_480))
            return canvas.bitmap
        }
        // The caption over the picture is kept exact while it shows.
        XCTAssertFalse(draw(0).photoRegions.contains(Rect(0, 0, 320, 240)))
        let frame = draw(5)
        // Fit: 320x240 fills the screen; the caption is gone after 3 s.
        XCTAssertEqual(frame.photoRegions, [Rect(0, 0, 320, 240)])
    }

    func testPixelArtStaysExact() throws {
        let small = photo(40, 30)
        try PNG.encode(small).write(to: dir.appendingPathComponent("tiny.png"))
        let screen = MediaScreen(directory: dir, settings: MemoryPageSettings())
        screen.prefetch = false
        XCTAssertEqual(render(screen, at: 5).photoRegions, [])
    }

    func testGIFPacingCountsJPEG() {
        let frames = (0..<6).map { i -> Bitmap in
            let b = photo(320, 240)
            for k in b.pixels.indices { b.pixels[k] = b.pixels[k] &+ UInt32(i * 0x0400_0000) }
            return b
        }
        let delays = [TimeInterval](repeating: 0.1, count: 6)
        let exact = MediaLoader.linkSlowdown(frames: frames, delays: delays, budget: 30_000)
        let lossy = MediaLoader.linkSlowdown(frames: frames, delays: delays, budget: 30_000, jpeg: true)
        XCTAssertGreaterThan(exact, 3 * lossy)
    }

    /// The PATH is searched the way each system spells it.
    func testFFmpegIsFoundOnThePath() throws {
        #if os(Windows)
        let name = "ffmpeg.exe", env = ["Path": "C:\\nowhere;" + dir.path]
        #else
        let name = "ffmpeg", env = ["PATH": "/nowhere:" + dir.path]
        #endif
        let file = dir.appendingPathComponent(name)
        try Data().write(to: file)
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #endif
        let found = try XCTUnwrap(VideoReader.ffmpegPath(environment: env))
        XCTAssertTrue(found.hasSuffix(name), found)
        XCTAssertTrue(FileManager.default.fileExists(atPath: found))
    }

    private func makeClip(seconds: Int = 2) throws -> URL? {
        guard let ffmpeg = VideoReader.ffmpegPath() else { return nil }
        let url = dir.appendingPathComponent("clip.mp4")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=320x240:rate=10",
                       "-t", "\(seconds)", "-pix_fmt", "yuv420p", url.path]
        p.standardInput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? url : nil
    }

    private func waitForFrame(_ player: VideoPlayer, at t: Double) -> Bitmap? {
        for _ in 0..<200 {
            if let f = player.frame(at: t) { return f }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return nil
    }

    func testVideoPlayerDeliversTimedFramesAndLoops() throws {
        guard let url = try makeClip() else { throw XCTSkip("ffmpeg not installed") }
        let info = try XCTUnwrap(VideoReader.probe(url))
        XCTAssertEqual(info.width, 320)
        XCTAssertEqual(info.fps, 10, accuracy: 0.01)
        XCTAssertEqual(info.duration, 2, accuracy: 0.05)
        let player = try XCTUnwrap(VideoPlayer(url: url))
        let a = try XCTUnwrap(waitForFrame(player, at: 0))
        XCTAssertEqual(a.photoRegions, [Rect(0, 0, 320, 240)])
        // Half a second later the picture has moved on.
        var b: Bitmap?
        for _ in 0..<200 {
            b = player.frame(at: 0.5)
            if let b, b.pixels != a.pixels { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertNotEqual(b?.pixels, a.pixels)
        // Past the end it loops (frame 2.0 s is frame 0 again).
        var looped: Bitmap?
        for t in stride(from: 0.6, through: 2.0, by: 0.1) {
            for _ in 0..<100 {
                looped = player.frame(at: t)
                Thread.sleep(forTimeInterval: 0.005)
                if t < 2 { break }
            }
        }
        XCTAssertEqual(looped?.pixels, a.pixels)
        player.stop()
        XCTAssertFalse(player.isRunning)
    }

    func testVideoPlayerShutsDownWhenNobodyAsks() throws {
        guard let url = try makeClip() else { throw XCTSkip("ffmpeg not installed") }
        let player = try XCTUnwrap(VideoPlayer(url: url))
        player.idleTimeout = 0.3
        XCTAssertNotNil(waitForFrame(player, at: 0))
        XCTAssertTrue(player.isRunning)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(player.isRunning, "ffmpeg stopped while the page was away")
        // Coming back restarts it where it was.
        XCTAssertNotNil(waitForFrame(player, at: 1.0))
        XCTAssertTrue(player.isRunning)
    }

    /// The media page's playback clock only runs while it is drawn.
    func testMediaPagePausesVideoWhileAway() throws {
        guard let url = try makeClip(seconds: 4) else { throw XCTSkip("ffmpeg not installed") }
        _ = url
        let screen = MediaScreen(directory: dir, settings: MemoryPageSettings())
        screen.prefetch = false
        let deck = Deck(screens: [screen])
        func draw(_ t: Double) -> Bitmap {
            let canvas = Canvas(width: Display.width, height: Display.height)
            deck.render(into: canvas, time: t, date: Date(timeIntervalSince1970: 1_796_646_480))
            return canvas.bitmap
        }
        var t = 0.0
        // Play one second (frames arrive asynchronously).
        while t < 3.5 { _ = draw(t); t += 0.1; Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(screen.framesPerSecond, 10)
        let before = draw(t)
        // Away for 30 s, then back: the picture continues from where it was,
        // not 30 s later.
        t += 30
        let after = draw(t)
        XCTAssertEqual(before.photoRegions, [Rect(0, 0, 320, 240)])
        XCTAssertEqual(after.photoRegions, [Rect(0, 0, 320, 240)])
        XCTAssertLessThan(screen.playClock, 4, "the clock stood still while away")
        XCTAssertEqual(screen.index, 0, "still on the clip")
    }
}
