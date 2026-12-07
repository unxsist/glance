import Foundation
import GlanceCore

// Board simulator: renders screens to PNG without a Mac or a board.
//
//   glance-sim list
//   glance-sim render <id|all> [--out DIR] [--time SECONDS] [--theme NAME] [--scale N] [--attention N]
//   glance-sim sheet [--out FILE] [--theme NAME] [--scale N]
//   glance-sim frames <id> [--out DIR] [--fps N] [--seconds N] [--scale N]   (numbered PNGs for a GIF)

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
    for entry in Gallery.all { print("\(entry.id)\t\(entry.summary)") }

case "render":
    guard let target = arguments.first else { fail("usage: glance-sim render <id|all> [--out DIR]") }
    let out = URL(fileURLWithPath: option("--out") ?? "sim-out")
    let entries = target == "all" ? Gallery.all : Gallery.all.filter { $0.id == target }
    if entries.isEmpty { fail("no screen named \(target); try `glance-sim list`") }
    for entry in entries {
        let url = out.appendingPathComponent("\(entry.id).png")
        try PNG.write(upscaled(render(entry, at: time)), to: url)
        print(url.path)
    }

case "frames":
    guard let target = arguments.first, let entry = Gallery.entry(target) else { fail("usage: glance-sim frames <id> [--out DIR]") }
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
    let entries = Gallery.all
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

default:
    fail("unknown command \(command); use list, render, frames or sheet")
}
