import Foundation
import GlanceCore
import GlanceProtocol

// glance-proto timeline: what the panel shows during a page slide, and
// where the time between two frames goes, on the modelled link of
// `LinkTimeline` (a real session and virtual board, measured board costs).
//
//   glance-proto timeline [--from PAGE] [--to PAGE] [--baud N] [--right] [--steps]
//                         [--scenario N] [--phases N]
//
// The figures in docs/protocol.md (sections 5.1 and 10) come from here.

private struct Scenario {
    var name: String
    var costs: LinkTimeline.BoardCosts
    var host: LinkTimeline.Host
    var firmware: (UInt8, UInt8, UInt8)
    /// The session may scroll the panel.
    var slide: Bool
    /// Seconds per byte and latency each way of a Wi-Fi link; nil is serial.
    var wifi: (secondsPerByte: Double, latency: Double)?
}

private struct SlideRun {
    /// Columns of the new page on the panel after each frame of the slide.
    var positions: [Int] = []
    var seconds = 0.0
    var frames: [LinkTimeline.Frame] = []
    /// Longest time the panel stood still between two positions.
    var longestGap = 0.0
}

private func page(_ deck: Deck, time: Double) -> Bitmap {
    let canvas = Canvas(width: Display.width, height: Display.height)
    deck.render(into: canvas, time: time, date: fixedDate)
    return canvas.bitmap
}

/// One slide, the finger lifting `phase` seconds after a render tick.
private func slide(_ s: Scenario, from: Gallery.Entry, to: Gallery.Entry, direction: Direction, baud: Int, phase: Double) -> SlideRun {
    let screens = direction == .left ? [from.make(), to.make()] : [to.make(), from.make()]
    let deck = Deck(screens: screens)
    if direction == .right { deck.show(from.id) }
    let old = page(deck, time: 0)
    let timeline = LinkTimeline(costs: s.costs, host: s.host, firmware: s.firmware, fasterRates: baud > Wire.baudRate ? [baud] : []) { session, _ in
        session.allowSlide = s.slide
        session.weighsDeflateCost = s.host.justInTime
    }
    if let wifi = s.wifi {
        timeline.secondsPerByte = wifi.secondsPerByte
        timeline.bridgeLatency = wifi.latency
    }
    deck.invalidate()
    timeline.render = { t in
        guard deck.needsFrame(at: t) else { return nil }
        // This host draws a transition for the moment the frame lands.
        if s.host.justInTime { deck.transitionLead = timeline.session.largeFrameSeconds ?? 0 }
        return page(deck, time: t)
    }
    timeline.run(until: 5)
    let swipe = 5 + phase
    let before = timeline.frames.count
    timeline.at(swipe) {
        if s.slide, timeline.session.canSlide {
            // The engine's part: the deck leaves the slide to the board.
            deck.onSlide = { _ in true }
            deck.show(to.id, at: timeline.now, sliding: direction)
            timeline.session.slide(to: page(deck, time: timeline.now), direction: direction)
        } else {
            deck.show(to.id, at: timeline.now, sliding: direction)
            if s.host.pumpsAfterRender { timeline.session.pump() }
        }
    }
    timeline.run(until: swipe + 1.5)
    let new = Pixels.rgb565(page(deck, time: swipe + 2))
    let oldPixels = Pixels.rgb565(old)
    var run = SlideRun()
    var last = swipe
    var shown = oldPixels
    for f in timeline.frames.dropFirst(before) where f.shownAt > swipe && !f.picture.isEmpty {
        guard f.picture != shown else { continue }
        shown = f.picture
        run.frames.append(f)
        run.longestGap = max(run.longestGap, f.shownAt - last)
        last = f.shownAt
        run.positions.append(columns(of: f.picture, from: oldPixels, to: new, direction: direction))
        if f.picture == new {
            run.seconds = f.shownAt - swipe
            break
        }
    }
    return run
}

/// How far a picture of a slide is: the number of columns of the new page
/// on it, judged on a few rows the deck's overlays stay away from. -1 when
/// it is neither page nor anything between.
private func columns(of picture: [UInt16], from: [UInt16], to: [UInt16], direction: Direction) -> Int {
    let w = Wire.width
    for n in 0...w {
        var same = true
        for y in [40, 90, 120, 150, 200] where same {
            let row = y * w
            for x in 0..<w {
                let expected: UInt16
                if direction == .left {
                    expected = x < w - n ? from[row + x + n] : to[row + x - (w - n)]
                } else {
                    expected = x < n ? to[row + x + w - n] : from[row + x - n]
                }
                if picture[row + x] != expected {
                    same = false
                    break
                }
            }
        }
        if same { return n }
    }
    return -1
}

private func median(_ values: [Double]) -> Double {
    let s = values.sorted()
    return s.isEmpty ? 0 : s[s.count / 2]
}

func timelineCommand() {
    let baud = Int(option("--baud") ?? "2000000") ?? 2_000_000
    let fromID = option("--from") ?? "kit-rows", toID = option("--to") ?? "kit-cockpit"
    let direction: Direction = arguments.contains("--right") ? .right : .left
    let listSteps = arguments.contains("--steps")
    let only = option("--scenario").flatMap { Int($0) }
    let phases = max(1, Int(option("--phases") ?? "8") ?? 8)
    guard let from = Gallery.entry(fromID), let to = Gallery.entry(toID) else { fail("unknown page; see `glance-sim --list`") }
    guard from.make().framesPerSecond == 0, to.make().framesPerSecond == 0 else { fail("pick two pages that do not animate") }

    let scenarios = [
        Scenario(name: "0.4 board, 0.4 host: slide rendered by the host", costs: .firmware04, host: .timerOnly, firmware: (0, 4, 0), slide: false),
        Scenario(name: "0.4 board, this host: slide rendered by the host", costs: .firmware04, host: .init(), firmware: (0, 4, 0), slide: false),
        Scenario(name: "0.5 board, link.slide off: rendered by the host", costs: .firmware05, host: .init(), firmware: (0, 5, 0), slide: false),
        Scenario(name: "0.5 board: slide scrolled by the panel", costs: .firmware05, host: .init(), firmware: (0, 5, 0), slide: true),
        Scenario(name: "0.5 board on Wi-Fi, rendered by the host", costs: .firmware05, host: .init(), firmware: (0, 5, 0), slide: false,
                 wifi: (1.0 / 354_000, 0.003)),
        Scenario(name: "0.5 board on Wi-Fi, scrolled by the panel", costs: .firmware05, host: .init(), firmware: (0, 5, 0), slide: true,
                 wifi: (1.0 / 354_000, 0.003)),
    ]
    print("page slide \(fromID) -> \(toID), \(direction == .left ? "left" : "right"), serial at \(baud) baud; \(phases) swipe\(phases == 1 ? "" : "s") at different moments of the 20 ms render tick")
    print("positions = pictures the panel showed from the swipe to the whole new page, the last one included\n")
    for (index, s) in scenarios.enumerated() where only == nil || only == index + 1 {
        let runs = (0..<phases).map { slide(s, from: from, to: to, direction: direction, baud: baud, phase: Double($0) * 0.02 / Double(phases)) }
        let counts = runs.map { Double($0.positions.count) }
        let times = runs.map(\.seconds)
        let gaps = runs.map(\.longestGap)
        print(String(format: "%@\n  positions %.0f (%.0f to %.0f), slide %.0f ms (%.0f to %.0f), longest stand-still %.0f ms",
                     s.name, median(counts), counts.min() ?? 0, counts.max() ?? 0,
                     median(times) * 1000, (times.min() ?? 0) * 1000, (times.max() ?? 0) * 1000, median(gaps) * 1000))
        let first = runs[0]
        print("  columns of the new page after each frame: " + first.positions.map(String.init).joined(separator: " "))
        let n = Double(max(1, first.frames.count))
        let bytes = first.frames.reduce(0) { $0 + $1.bytes }
        let wire = first.frames.reduce(0.0) { $0 + ($1.arrivedAt - $1.sentAt) }
        let decode = first.frames.reduce(0.0) { $0 + $1.decode }, panel = first.frames.reduce(0.0) { $0 + $1.panel }
        // The board works while bytes still arrive, so the parts overlap:
        // "after the last byte" is what decode and panel add to the wire.
        let tail = first.frames.reduce(0.0) { $0 + ($1.shownAt - $1.arrivedAt) }
        let ack = first.frames.reduce(0.0) { $0 + ($1.ackAt > 0 ? $1.ackAt - $1.shownAt : 0) }
        var waits = 0.0
        for (a, b) in zip(first.frames, first.frames.dropFirst()) where a.ackAt > 0 { waits += max(0, b.sentAt - a.ackAt) }
        print(String(format: "  per frame: %.0f bytes, %.1f ms on the line, board %.1f ms decode + %.1f ms panel (%.1f ms of it after the last byte), ACK back %.1f ms, host idle before the next %.1f ms",
                     Double(bytes) / n, wire / n * 1000, decode / n * 1000, panel / n * 1000, tail / n * 1000, ack / n * 1000, waits / max(1, n - 1) * 1000))
        if listSteps {
            for f in first.frames {
                print(String(format: "    %7.1f ms  %5d bytes  %2d draws  %5d px  scroll %3d", (f.shownAt - 5) * 1000, f.bytes, f.draws, f.pixels, f.scroll))
            }
        }
        print("")
    }
    if only == nil { smallUpdates(baud: baud) }
}

/// A page that changes a little, often (a clock's digits, a meter): how
/// long from the change to the panel.
private func smallUpdates(baud: Int) {
    print("small updates: a 17 x 5 pixel change 33 times a second, seconds from the change to the panel")
    for (name, costs, host, firmware) in [
        ("0.4 board, 0.4 host", LinkTimeline.BoardCosts.firmware04, LinkTimeline.Host.timerOnly, (UInt8(0), UInt8(4), UInt8(0))),
        ("0.4 board, this host", .firmware04, .init(), (0, 4, 0)),
        ("0.5 board, this host", .firmware05, .init(), (0, 5, 0)),
    ] {
        let timeline = LinkTimeline(costs: costs, host: host, firmware: firmware, fasterRates: baud > Wire.baudRate ? [baud] : []) { session, _ in
            session.weighsDeflateCost = host.justInTime
        }
        var drawn = -1
        var changedAt: [Double] = []
        timeline.render = { t in
            let tick = Int((t * 33).rounded(.down))
            guard tick != drawn else { return nil }
            drawn = tick
            changedAt.append(Double(tick) / 33)
            let b = Bitmap(width: Display.width, height: Display.height, fill: .black)
            var seed = UInt32(truncatingIfNeeded: tick) &* 2_654_435_761
            for y in 100..<105 {
                for x in 150..<167 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    b.pixels[y * Display.width + x] = seed >> 28 > 7 ? Color.white.packed : Color.black.packed
                }
            }
            return b
        }
        timeline.run(until: 9)
        // Frames are sent in the order they were rendered.
        let frames = timeline.frames.filter { $0.shownAt > 4 && $0.pixels > 0 && $0.pixels < 1000 }
        let made = changedAt.filter { $0 > 3.9 }
        var latencies: [Double] = []
        var i = 0
        for f in frames {
            while i + 1 < made.count, made[i + 1] <= f.sentAt { i += 1 }
            if i < made.count, made[i] <= f.sentAt { latencies.append(f.shownAt - made[i]) }
        }
        latencies.sort()
        let encodings = frames.isEmpty ? 0 : frames.reduce(0) { $0 + $1.bytes } / frames.count
        print(String(format: "  %@: median %.1f ms, worst %.1f ms, %.1f frames/s, %d bytes a frame",
                     name, median(latencies) * 1000, (latencies.last ?? 0) * 1000, Double(frames.count) / 5, encodings))
    }
}
