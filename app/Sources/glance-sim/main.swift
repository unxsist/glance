import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens

// Board simulator: renders screens to PNG without a Mac or a board.
//
//   glance-sim list
//   glance-sim render <id|all> [--out DIR] [--time SECONDS] [--theme NAME] [--scale N] [--attention N]
//   glance-sim sheet [--out FILE] [--theme NAME] [--scale N] [--prefix ID]   (contact sheet of screens whose id starts with ID)
//   glance-sim frames <id> [--out DIR] [--fps N] [--seconds N] [--scale N]   (numbered PNGs for a GIF)
//   glance-sim cost [id|all] [--theme NAME]   (full-frame size over the serial link: RLE565, DEFLATE565, with JPEG)
//   glance-sim linkcost <id> | --video FILE | --slideshow DIR [--hold S] | --scroll IMAGE [--speed PX/S]
//                       [--fps N] [--seconds N] [--baud N] [--save DIR] [--holo] [--no-hints] [--no-deflate]
//                       (frame rate the link gives, before and after JPEG; --no-deflate: a board with firmware before 0.4)
//   glance-sim wall list | render | frames | cost ...   (pages across several boards; see Wall.swift)

/// Every screen from every library, with sample data.
let galleryEntries: [Gallery.Entry] = Gallery.all + ScreensGallery.all + ControlGallery.galleryEntries

var arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    let value = arguments[i + 1]
    arguments.removeSubrange(i...i + 1)
    return value
}

func flag(_ name: String) -> Bool {
    guard let i = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: i)
    return true
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let holoLook = flag("--holo")
/// --no-hints: drop photo regions so only auto-detection picks JPEG, as for
/// a screen mirror, whose captures carry no hints.
let noHints = flag("--no-hints")
/// --no-deflate: model a board with firmware before 0.4 (RLE565 only).
let noDeflate = flag("--no-deflate")
let command = arguments.isEmpty ? "list" : arguments.removeFirst()
let scale = max(1, Int(option("--scale") ?? "2") ?? 2)
let time = Double(option("--time") ?? "1.0") ?? 1.0
let attention = Int(option("--attention") ?? "0") ?? 0
let themeName = option("--theme") ?? "Neon"
guard let theme = Theme.all.first(where: { $0.name.lowercased() == themeName.lowercased() }) else {
    fail("unknown theme \(themeName); have \(Theme.all.map(\.name).joined(separator: ", "))")
}
if Assets.shared.root == nil { fail("assets folder not found; set GLANCE_ASSETS") }

/// A fixed wall-clock time so renders are reproducible.
let fixedDate = Date(timeIntervalSince1970: 1_796_646_480)

func render(_ entry: Gallery.Entry, at time: Double) -> Bitmap {
    let deck = Deck(screens: [entry.make()], theme: theme)
    deck.attention = attention
    let canvas = Canvas(width: Display.width, height: Display.height)
    deck.render(into: canvas, time: time, date: fixedDate.addingTimeInterval(time))
    return canvas.bitmap
}

func upscaled(_ bitmap: Bitmap) -> Bitmap {
    scale == 1 ? bitmap : bitmap.scaled(width: bitmap.width * scale, height: bitmap.height * scale)
}

switch command {
case "list":
    for entry in galleryEntries { print("\(entry.id)\t\(entry.summary)") }

case "render":
    guard let target = arguments.first else { fail("usage: glance-sim render <id|all> [--out DIR]") }
    let out = URL(fileURLWithPath: option("--out") ?? "sim-out")
    let entries = target == "all" ? galleryEntries : galleryEntries.filter { $0.id == target }
    if entries.isEmpty { fail("no screen named \(target); try `glance-sim list`") }
    for entry in entries {
        let url = out.appendingPathComponent("\(entry.id).png")
        try PNG.write(upscaled(render(entry, at: time)), to: url)
        print(url.path)
    }

case "frames":
    guard let target = arguments.first, let entry = galleryEntries.first(where: { $0.id == target }) else { fail("usage: glance-sim frames <id> [--out DIR]") }
    let out = URL(fileURLWithPath: option("--out") ?? "sim-out/\(target)-frames")
    let fps = Double(option("--fps") ?? "10") ?? 10
    let seconds = Double(option("--seconds") ?? "3") ?? 3
    // One deck for the whole run so screens keep their animation state.
    let deck = Deck(screens: [entry.make()], theme: theme)
    deck.attention = attention
    for frame in 0..<Int(fps * seconds) {
        let t = Double(frame) / fps
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.render(into: canvas, time: t, date: fixedDate.addingTimeInterval(t))
        try PNG.write(upscaled(canvas.bitmap), to: out.appendingPathComponent(String(format: "%04d.png", frame)))
    }
    print(out.path)

case "sheet":
    let out = URL(fileURLWithPath: option("--out") ?? "sim-out/sheet.png")
    let prefix = option("--prefix") ?? ""
    let entries = galleryEntries.filter { $0.id.hasPrefix(prefix) }
    if entries.isEmpty { fail("no screen id starts with \(prefix)") }
    let columns = min(3, max(1, entries.count))
    let rows = (entries.count + columns - 1) / columns
    let gap = 8
    let cellW = Display.width * scale, cellH = Display.height * scale
    let sheet = Canvas(width: columns * (cellW + gap) + gap, height: rows * (cellH + gap) + gap, fill: Color(0x101014))
    for (i, entry) in entries.enumerated() {
        let x = gap + (i % columns) * (cellW + gap), y = gap + (i / columns) * (cellH + gap)
        sheet.draw(upscaled(render(entry, at: time)), at: Point(x, y))
    }
    try PNG.write(sheet.bitmap, to: out)
    print(out.path)

case "cost":
    // A full repaint through the real frame encoder: exact as a board with
    // firmware before 0.4 gets it (RLE565/RAW565) and as one with 0.4 does
    // (DEFLATE565 where smaller), the time each takes on the link at
    // 921600 and 2000000 baud, and both again with JPEG for photographic
    // areas.
    let target = arguments.first ?? "all"
    let entries = target == "all" ? galleryEntries : galleryEntries.filter { $0.id == target }
    if entries.isEmpty { fail("no screen named \(target); try `glance-sim list`") }
    func kb(_ b: Int) -> String { String(format: "%.1f", Double(b) / 1000) }
    func ms(_ b: Int, _ baud: Int) -> String { "\(Int((Double(b) * 10 / Double(baud) * 1000).rounded()))" }
    print("screen\tRLE565 KB\tDEFLATE565 KB\tRLE/DEFLATE\tRLE ms at 921600\tDEFLATE ms at 921600\tRLE ms at 2M\tDEFLATE ms at 2M\tRLE+JPEG KB\tDEFLATE+JPEG KB\tJPEG area\t(theme \(theme.name))")
    var totalRLE = 0, totalDeflate = 0
    for entry in entries {
        let bitmap = render(entry, at: time)
        let exact = FrameEncoder.encodedSize(of: bitmap)
        let deflate = FrameEncoder.encodedSize(of: bitmap, deflate: true)
        let encoder = FrameEncoder()
        encoder.allowJPEG = true
        let frame = encoder.encodeFrame(bitmap, seq: 0)
        let jpeg = frame?.bytes.count ?? 0
        let both = FrameEncoder.encodedSize(of: bitmap, jpeg: true, deflate: true)
        let area = frame?.commands.filter { $0.encoding == .jpeg }.reduce(0) { $0 + $1.w * $1.h } ?? 0
        // The budget is for the boards that get the most bytes: firmware
        // before 0.4.
        let flag = jpeg > 45_000 ? "\tOVER 45 KB before 0.4" : ""
        totalRLE += exact
        totalDeflate += deflate
        print("\(entry.id)\t\(kb(exact))\t\(kb(deflate))\t\(String(format: "%.1f", Double(exact) / Double(max(1, deflate))))\t\(ms(exact, 921_600))\t\(ms(deflate, 921_600))\t\(ms(exact, 2_000_000))\t\(ms(deflate, 2_000_000))\t\(kb(jpeg))\t\(kb(both))\t\(area * 100 / (Display.width * Display.height))%\(flag)")
    }
    if entries.count > 1 {
        print("total\t\(kb(totalRLE))\t\(kb(totalDeflate))\t\(String(format: "%.1f", Double(totalRLE) / Double(max(1, totalDeflate))))\t\(ms(totalRLE, 921_600))\t\(ms(totalDeflate, 921_600))\t\(ms(totalRLE, 2_000_000))\t\(ms(totalDeflate, 2_000_000))")
    }

case "linkcost":
    // What moving content costs on the wire and what frame rate the link
    // then gives, before (exact only) and after (JPEG where it pays), with
    // the session's flow control: one frame in flight, frames rendered
    // meanwhile dropped, refinement when nothing new is waiting.
    let fps = Double(option("--fps") ?? "10") ?? 10
    let seconds = Double(option("--seconds") ?? "10") ?? 10
    let baud = Double(option("--baud") ?? "921600") ?? 921_600
    let source: LinkSource
    var label: String
    if let video = option("--video") {
        source = .video(URL(fileURLWithPath: video))
        label = "video \(URL(fileURLWithPath: video).lastPathComponent)"
    } else if let dir = option("--slideshow") {
        let hold = Double(option("--hold") ?? "3") ?? 3
        source = .slideshow(URL(fileURLWithPath: dir), hold: hold)
        label = "slideshow \(dir), \(hold) s a picture"
    } else if let image = option("--scroll") {
        let speed = Double(option("--speed") ?? "40") ?? 40
        source = .scroll(URL(fileURLWithPath: image), pixelsPerSecond: speed)
        label = "scrolling \(URL(fileURLWithPath: image).lastPathComponent) at \(Int(speed)) px/s"
    } else {
        guard let target = arguments.first, let entry = galleryEntries.first(where: { $0.id == target }) else {
            fail("usage: glance-sim linkcost <id> | --video FILE | --slideshow DIR [--hold S] | --scroll IMAGE [--speed PX/S]  [--holo] [--no-hints] [--fps N] [--seconds N] [--baud N]")
        }
        source = .screen(entry)
        label = target
    }
    let save = option("--save")
    print("\(label): \(Int(fps)) fps for \(Int(seconds)) s on a \(Int(baud)) baud link, \(noDeflate ? "RLE565 only (firmware before 0.4)" : "with DEFLATE565")")
    for jpeg in [false, true] {
        var sim = LinkSimulator(bytesPerSecond: baud / 10, jpeg: jpeg, deflate: !noDeflate)
        sim.turnaround = 0.004
        let plain = source.renderer(theme: theme, fps: fps)
        // --holo: the screen mirror's posterised look, which is never JPEG.
        let render: (Double) -> Bitmap? = holoLook ? { t in plain(t).map { Poster.holo($0, theme: theme) } }
            : noHints ? { t in plain(t).map { b in b.photoRegions = []; return b } } : plain
        let r = sim.run(seconds: seconds, fps: fps, render: render)
        let name = jpeg ? "with JPEG" : "exact    "
        var line = String(format: "  %@  first frame %.1f KB (%.2f s), then %.1f frames/s, %.1f KB a frame, %.1f KB/s (%d%% of the link)",
                          name, Double(r.firstFrameBytes) / 1000, r.firstFrameSeconds, r.framesPerSecond,
                          Double(r.bytes) / Double(max(1, r.frames + r.refinements)) / 1000, r.bytesPerSecond / 1000,
                          Int(r.bytesPerSecond * 100 / (baud / 10)))
        if jpeg, r.lossyBytes > 0 {
            line += String(format: ", JPEG %d%% of bytes, mean quality %.0f, %d refinements", r.lossyBytes * 100 / max(1, r.bytes), r.meanQuality, r.refinements)
        }
        print(line)
        if let save {
            let url = URL(fileURLWithPath: save).appendingPathComponent(jpeg ? "board-jpeg.png" : "board-exact.png")
            try PNG.write(upscaled(Pixels.bitmap(r.shown, width: Display.width, height: Display.height)), to: url)
            print("  board at the end: \(url.path)")
        }
    }

case "wall": wallCommand()

default:
    fail("unknown command \(command); use list, render, frames, sheet, cost, linkcost or wall")
}

/// Moving content for `linkcost`.
enum LinkSource {
    case screen(Gallery.Entry)
    case video(URL)
    case slideshow(URL, hold: Double)
    case scroll(URL, pixelsPerSecond: Double)

    /// A frame source for `LinkSimulator`: nil when nothing changed.
    func renderer(theme: Theme, fps: Double) -> (Double) -> Bitmap? {
        switch self {
        case .screen(let entry):
            let deck = Deck(screens: [entry.make()], theme: theme)
            return { t in
                guard deck.needsFrame(at: t) else { return nil }
                let canvas = Canvas(width: Display.width, height: Display.height)
                deck.render(into: canvas, time: t, date: fixedDate.addingTimeInterval(t))
                return canvas.bitmap
            }
        case .video(let url):
            guard let info = VideoReader.probe(url) else { fail("cannot read \(url.path) (is ffmpeg installed?)") }
            let reader: VideoReader
            do { reader = try VideoReader(url: url, sourceFPS: info.fps, loop: true) } catch { fail("\(error)") }
            return { t in
                // Frames for the time that passed; the latest one is shown.
                var newest: Bitmap?
                while reader.position <= t, let f = reader.next() { newest = f }
                newest?.photoRegions = [Rect(0, 0, Display.width, Display.height)]
                return newest
            }
        case .slideshow(let dir, let hold):
            let screen = MediaScreen(directory: dir, settings: MemoryPageSettings())
            screen.stillDuration = hold
            screen.prefetch = false
            let deck = Deck(screens: [screen], theme: theme)
            return { t in
                guard deck.needsFrame(at: t) else { return nil }
                let canvas = Canvas(width: Display.width, height: Display.height)
                deck.render(into: canvas, time: t, date: fixedDate.addingTimeInterval(t))
                return canvas.bitmap
            }
        case .scroll(let url, let speed):
            guard let data = try? Data(contentsOf: url), let image = try? MediaLoader.decode(data, ext: url.pathExtension.lowercased()).frames[0] else {
                fail("cannot read \(url.path)")
            }
            // Shown 1:1 in width like a mirrored window, scrolled down and back.
            let scaled = image.width > Display.width
                ? image.scaled(width: Display.width, height: max(Display.height, image.height * Display.width / image.width))
                : image
            let travel = max(1, scaled.height - Display.height)
            var last = -1
            return { t in
                let p = Int(t * speed) % (2 * travel)
                let y = p < travel ? p : 2 * travel - p
                guard y != last else { return nil }
                last = y
                let canvas = Canvas(width: Display.width, height: Display.height, fill: .black)
                canvas.draw(scaled, at: Point(0, -y))
                return canvas.bitmap
            }
        }
    }
}
