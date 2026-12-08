import Foundation
import GlanceControl
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// glancectl play: a video file (or stdin) on a board's canvas page, through
// the control API. ffmpeg decodes and scales; frames go up as raw RGB.
//
// Pacing: frames are due at their video time on the wall clock; when the
// upload falls behind, late frames are skipped. The server reports how many
// frames per second the board's link can carry (measured delivery rate over
// recent frame size), and frames are not sent faster than that, since the
// session would only drop the extra ones.
// The encoder itself trades JPEG quality for frame rate. When the canvas page
// is not on screen (someone swiped away), playback pauses and resumes where
// it was once the page is back.

let playUsage = [
    "  play FILE|- [--fps N] [--fill] [--loop] [--seconds S] [--keep] [--capture DIR [--every S]]",
    "                                       play a video on the canvas page (needs ffmpeg); pauses while",
    "                                       the page is swiped away; --capture saves the board's own",
    "                                       pixels (virtual boards) next to the source frames",
].joined(separator: "\n")

func playVideo() {
    let path = positional("FILE")
    let maxFPS = Double(option("--fps") ?? "15") ?? 15
    let fill = flag("--fill")
    let loop = flag("--loop")
    let keep = flag("--keep")
    let limit = option("--seconds").flatMap(Double.init)
    let captureDir = option("--capture").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    let captureEvery = Double(option("--every") ?? "2") ?? 2
    let sourceFPSOption = option("--source-fps").flatMap(Double.init)
    finishArgs()

    guard VideoReader.ffmpegPath() != nil else { fail("ffmpeg not found; install it or set GLANCE_FFMPEG") }
    let url = path == "-" ? URL(fileURLWithPath: "/dev/stdin") : URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    let info = path == "-" ? nil : VideoReader.probe(url)
    if path != "-", info == nil { fail("cannot read \(path) as video") }
    let sourceFPS = sourceFPSOption ?? info?.fps ?? 25
    let c = client()
    let board = ControlClient.escape(boardOption ?? "default")
    // A wall plays at the wall's size (its video status says how big).
    let wallSize = board == "wall" ? (try? c.call("GET", "/v1/boards/wall/video")) : nil
    let reader: VideoReader
    do {
        reader = try VideoReader(url: url, width: wallSize?["width"]?.int ?? Display.width, height: wallSize?["height"]?.int ?? Display.height, placement: fill ? .fill : .fit, sourceFPS: sourceFPS, maxFPS: maxFPS, loop: loop && path != "-")
    } catch {
        fail("\(error)")
    }
    if let captureDir {
        do { try FileManager.default.createDirectory(at: captureDir, withIntermediateDirectories: true) } catch { fail("\(error)") }
    }

    let frameQuery = "w=\(reader.width)&h=\(reader.height)&format=rgb24"
    func post(_ rgb: Data, focus: Bool) -> JSONValue {
        do {
            let reply = try c.http.send("POST", "/v1/boards/\(board)/video/frame?\(frameQuery)\(focus ? "&focus=1" : "")",
                                        headers: ["Authorization": "Bearer \(c.token)", "Content-Type": "application/octet-stream"],
                                        body: rgb, timeout: 10)
            guard (200..<300).contains(reply.status) else { fail(reply.json?["error"]?.string ?? "HTTP \(reply.status)") }
            return reply.json ?? [:]
        } catch {
            fail("cannot reach Glance: \(error)", code: 4)
        }
    }
    func stop() {
        if !keep { _ = try? c.raw("DELETE", "/v1/boards/\(board)/video") }
    }

    // Ctrl-C ends the video cleanly.
    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    interrupt.setEventHandler {
        reader.stop()
        stop()
        exit(130)
    }
    interrupt.resume()

    let clock = { ProcessInfo.processInfo.systemUptime }
    var origin = clock()        // wall time of video time 0, moved by pauses
    var sent = 0, skipped = 0, pauses = 0
    var linkFPS: Double?
    var lastSent = -Double.infinity
    var nextCapture = captureDir == nil ? Double.infinity : min(1, captureEvery)
    var captures: [(String, Double)] = []
    let started = clock()

    while true {
        let pts = reader.position
        if let limit, pts >= limit { break }
        guard let rgb = reader.nextRGB() else { break }
        let due = origin + pts
        var now = clock()
        if now < due {
            Thread.sleep(forTimeInterval: due - now)
            now = clock()
        } else if now - due > 0.5 / reader.fps, sent > 0, pts < nextCapture {
            skipped += 1  // behind: drop this one
            continue
        }
        // No point sending faster than the link can carry: the session would
        // only drop the extra frames.
        if let linkFPS, linkFPS > 0.5, sent > 0, pts < nextCapture, now - lastSent < 0.9 / linkFPS {
            skipped += 1
            continue
        }
        var status = post(rgb, focus: sent == 0)
        sent += 1
        lastSent = now
        linkFPS = status["linkFPS"]?.double

        if pts >= nextCapture, let captureDir {
            // Give the frame time to cross the link, then compare.
            Thread.sleep(forTimeInterval: 0.3)
            let name = String(format: "t%06.2f", pts)
            let source = VideoReader.bitmap(rgb: rgb, width: reader.width, height: reader.height)
            do {
                let png = try c.raw("GET", "/v1/boards/\(board)/screenshot?from=board")
                guard png.status == 200 else {
                    fail("board pixels: \(png.json?["error"]?.string ?? "HTTP \(png.status)") (captures need a virtual board)")
                }
                try PNG.write(source, to: captureDir.appendingPathComponent("\(name)-source.png"))
                try png.body.write(to: captureDir.appendingPathComponent("\(name)-board.png"))
                let shown = try Bitmap(png: png.body)
                let psnr = playPSNR(source, shown)
                captures.append((name, psnr))
                print(String(format: "capture %@: board vs source %.1f dB  %@", name, psnr, captureDir.appendingPathComponent("\(name)-board.png").path))
            } catch {
                fail("capture: \(error)")
            }
            nextCapture += captureEvery
            origin += 0.3
        }

        if status["visible"]?.bool == false {
            // Swiped away: pause until the canvas page is back.
            pauses += 1
            FileHandle.standardError.write(Data("glancectl: canvas page not shown; paused\n".utf8))
            let pausedAt = clock()
            while status["visible"]?.bool == false {
                Thread.sleep(forTimeInterval: 0.5)
                status = (try? c.call("GET", "/v1/boards/\(board)/video")) ?? status
            }
            origin += clock() - pausedAt
            FileHandle.standardError.write(Data("glancectl: resumed\n".utf8))
        }
    }
    reader.stop()
    stop()
    let wall = clock() - started
    print(String(format: "played %.1f s: %d frames sent (%.1f/s), %d skipped, %d pauses, link %@",
                 reader.position, sent, Double(sent) / max(0.001, wall), skipped, pauses,
                 linkFPS.map { String(format: "%.1f frames/s", $0) } ?? "rate unknown"))
    if !captures.isEmpty {
        let mean = captures.map(\.1).reduce(0, +) / Double(captures.count)
        print(String(format: "%d captures, mean %.1f dB", captures.count, mean))
    }
}

/// PSNR of two same-size bitmaps over RGB, 8-bit.
func playPSNR(_ a: Bitmap, _ b: Bitmap) -> Double {
    guard a.width == b.width, a.height == b.height else { return 0 }
    var sum = 0.0
    for i in a.pixels.indices {
        let p = a.pixels[i], q = b.pixels[i]
        for shift in [24, 16, 8] as [UInt32] {
            let d = Double(Int((p >> shift) & 0xFF) - Int((q >> shift) & 0xFF))
            sum += d * d
        }
    }
    let mse = sum / Double(a.pixels.count * 3)
    return mse == 0 ? 99 : 10 * log10(255 * 255 / mse)
}
