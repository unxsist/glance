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
//   glance-sim cost [id|all] [--theme NAME]   (full-frame size over the serial link, PackBits on RGB565)

/// Every screen from every library, with sample data.
let galleryEntries: [Gallery.Entry] = Gallery.all + ScreensGallery.all + ControlGallery.galleryEntries

var arguments = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    let value = arguments[i + 1]
    arguments.removeSubrange(i...i + 1)
    return value
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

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
    // A full repaint is sent as RGB565 pixels run-length coded with PackBits
    // over 16-bit units; the link carries about 90 KB/s.
    let target = arguments.first ?? "all"
    let entries = target == "all" ? galleryEntries : galleryEntries.filter { $0.id == target }
    if entries.isEmpty { fail("no screen named \(target); try `glance-sim list`") }
    print("screen\tbytes\tKB\tms@90KB/s\t(theme \(theme.name), raw \(Display.width * Display.height * 2) bytes)")
    for entry in entries {
        let bytes = packBitsCost(render(entry, at: time))
        let flag = bytes > 45_000 ? "\tOVER 45 KB" : ""
        print("\(entry.id)\t\(bytes)\t\(String(format: "%.1f", Double(bytes) / 1000))\t\(Int(Double(bytes) / 90.0))\(flag)")
    }

case "linkcost":
    // What an animated screen costs on the wire: runs it through the real
    // frame encoder at a frame rate and reports bytes per second. The link
    // carries about 90 KB/s, shared with everything else on the page.
    guard let target = arguments.first, let entry = galleryEntries.first(where: { $0.id == target }) else {
        fail("usage: glance-sim linkcost <id> [--fps N] [--seconds N]")
    }
    let fps = Double(option("--fps") ?? "10") ?? 10
    let seconds = Double(option("--seconds") ?? "5") ?? 5
    let deck = Deck(screens: [entry.make()], theme: theme)
    deck.attention = attention
    let encoder = FrameEncoder()
    var first = 0, rest = 0, largest = 0, frames = 0
    for frame in 0..<Int(fps * seconds) {
        let t = Double(frame) / fps
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.render(into: canvas, time: t, date: fixedDate.addingTimeInterval(t))
        let bytes = encoder.encodeFrame(canvas.bitmap, seq: UInt16(frame & 0xFFFF))?.bytes.count ?? 0
        if frame == 0 { first = bytes } else { rest += bytes; largest = max(largest, bytes); frames += 1 }
    }
    let perSecond = Double(rest) / max(0.001, seconds - 1 / fps)
    print("\(target): first frame \(first) B, then \(frames) frames at \(Int(fps)) fps: avg \(rest / max(1, frames)) B, max \(largest) B, \(String(format: "%.1f", perSecond / 1000)) KB/s (\(Int(perSecond / 900))% of the link)")

default:
    fail("unknown command \(command); use list, render, frames, sheet, cost or linkcost")
}

/// Bytes to send `bitmap` as PackBits over RGB565 pixels: a run of 2...128
/// equal pixels costs a header byte plus one pixel, a literal stretch of up to
/// 128 pixels a header byte plus its pixels.
func packBitsCost(_ bitmap: Bitmap) -> Int {
    let pixels = bitmap.pixels.map { Color(packed: $0).rgb565 }
    var bytes = 0
    var i = 0
    var literal = 0
    while i < pixels.count {
        var run = 1
        while i + run < pixels.count, run < 128, pixels[i + run] == pixels[i] { run += 1 }
        if run >= 2 {
            if literal > 0 { bytes += 1 + literal * 2; literal = 0 }
            bytes += 3
            i += run
        } else {
            literal += 1
            if literal == 128 { bytes += 1 + 256; literal = 0 }
            i += 1
        }
    }
    if literal > 0 { bytes += 1 + literal * 2 }
    return bytes
}
