import Foundation
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens

// glance-sim wall: wall pages rendered across several boards.
//
//   glance-sim wall list
//   glance-sim wall render <id|all> [--boards N] [--columns N] [--flip I,J] [--spacing X[,Y]] [--missing I]
//                                   [--out DIR] [--scale N] [--time S] [--theme T] [--bare]
//   glance-sim wall frames <id> [--out DIR] [--fps N] [--seconds N] (same layout options)
//   glance-sim wall cost <id|all> [--seconds N] [--fps N] [--baud N] (per board: repaint and steady rate, in step)
//
// Boards are numbered from 1 in reading order. --flip turns those boards over
// (USB socket on the right); --missing leaves a board dark, as when unplugged.
// Images show the boards in their bezels on a dark desk, unless --bare.

let wallUsage = "usage: glance-sim wall list | render <id|all> | frames <id> | cost <id|all>  [--boards N] [--columns N] [--flip I,J] [--spacing X[,Y]] [--missing I] [--bare]"

struct WallSimLayout {
    var geometry: WallGeometry
    var missing: Set<String>

    static func fromOptions() -> WallSimLayout {
        let count = max(1, min(8, Int(option("--boards") ?? "3") ?? 3))
        let columns = max(1, Int(option("--columns") ?? "\(count)") ?? count)
        let flips = Set((option("--flip") ?? "").split(separator: ",").compactMap { Int($0) }.map { "b\($0)" })
        let spacing = (option("--spacing") ?? "0").split(separator: ",").compactMap { Double($0) }
        let missing = Set((option("--missing") ?? "").split(separator: ",").compactMap { Int($0) }.map { "b\($0)" })
        let ids = (1...count).map { "b\($0)" }
        let rows = stride(from: 0, to: count, by: columns).map { Array(ids[$0..<min(count, $0 + columns)]).map { Optional($0) } }
        let layout = WallLayout(rows: rows, flipped: flips, spacingX: spacing.first ?? 0, spacingY: spacing.dropFirst().first ?? spacing.first ?? 0)
        return WallSimLayout(geometry: WallGeometry(layout), missing: missing)
    }
}

/// The theme chosen with --theme (main.swift's is not visible here).
var wallTheme: Theme { Theme.all.first { $0.name.lowercased() == themeName.lowercased() } ?? .neon }

/// Renders wall pages the way the engine does: one canvas, one deck.
final class WallSimPage {
    let screen: WallScreen
    let deck: Deck
    let geometry: WallGeometry

    init(_ make: () -> WallScreen, geometry: WallGeometry) {
        screen = make()
        screen.arrange(geometry)
        deck = Deck(screens: [screen], theme: wallTheme)
        deck.showsOverlays = false
        self.geometry = geometry
    }

    func render(at t: Double) -> Bitmap {
        let canvas = Canvas(width: geometry.width, height: geometry.height)
        deck.render(into: canvas, time: t, date: fixedDate.addingTimeInterval(t))
        return canvas.bitmap
    }
}

/// The bezel picture (`app/Support/bezel.png`, 2 px a panel pixel).
let wallBezel: Bitmap? = {
    guard let root = Assets.shared.root else { return nil }
    let url = root.deletingLastPathComponent().appendingPathComponent("Support/bezel.png")
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? Bitmap(png: data)
}()

/// Each board's part of `wall`, in its bezel, on a dark desk: what the wall
/// looks like on the desk. Missing boards stay dark; --bare leaves the bezels out.
func wallPicture(_ wall: Bitmap, _ g: WallGeometry, scale k: Int, missing: Set<String> = [], bare: Bool = false) -> Bitmap {
    var parts: [String: Bitmap] = [:]
    for id in g.boards where !missing.contains(id) { parts[id] = g.cut(wall, for: id) }
    return WallPicture.render(parts: parts, geometry: g, bezel: bare ? nil : wallBezel, scale: k)
}

func wallCommand() {
    let sub = arguments.isEmpty ? "list" : arguments.removeFirst()
    let entries = WallCatalog.gallery()
    func pick(_ target: String) -> [(id: String, summary: String, make: () -> WallScreen)] {
        let list = target == "all" ? entries : entries.filter { $0.id == target }
        if list.isEmpty { fail("no wall page \(target); try `glance-sim wall list`") }
        return list
    }
    switch sub {
    case "list":
        for e in entries { print("\(e.id)\t\(e.summary)") }

    case "render":
        guard let target = arguments.first else { fail(wallUsage) }
        arguments.removeFirst()
        let layout = WallSimLayout.fromOptions()
        let bare = flag("--bare")
        let out = URL(fileURLWithPath: option("--out") ?? "sim-out/wall")
        for e in pick(target) {
            let page = WallSimPage(e.make, geometry: layout.geometry)
            let picture = wallPicture(page.render(at: time), layout.geometry, scale: scale, missing: layout.missing, bare: bare)
            let url = out.appendingPathComponent("\(e.id).png")
            do { try PNG.write(picture, to: url) } catch { fail("\(error)") }
            print(url.path)
        }

    case "frames":
        guard let target = arguments.first else { fail(wallUsage) }
        arguments.removeFirst()
        let layout = WallSimLayout.fromOptions()
        let bare = flag("--bare")
        let fps = Double(option("--fps") ?? "10") ?? 10
        let seconds = Double(option("--seconds") ?? "3") ?? 3
        let out = URL(fileURLWithPath: option("--out") ?? "sim-out/wall-\(target)-frames")
        guard let e = pick(target).first else { return }
        let page = WallSimPage(e.make, geometry: layout.geometry)
        for i in 0..<Int(fps * seconds) {
            let t = time + Double(i) / fps
            let picture = wallPicture(page.render(at: t), layout.geometry, scale: scale, missing: layout.missing, bare: bare)
            do { try PNG.write(picture, to: out.appendingPathComponent(String(format: "%04d.png", i))) } catch { fail("\(error)") }
        }
        print(out.path)

    case "cost":
        let target = arguments.first ?? "all"
        if !arguments.isEmpty { arguments.removeFirst() }
        let layout = WallSimLayout.fromOptions()
        let seconds = Double(option("--seconds") ?? "10") ?? 10
        let fps = Double(option("--fps") ?? "12") ?? 12
        let baud = Double(option("--baud") ?? "921600") ?? 921_600
        let g = layout.geometry
        print("wall \(g.layout.columns)x\(g.layout.rows), canvas \(g.width)x\(g.height), theme \(wallTheme.name), \(Int(baud)) baud, boards kept in step")
        for e in pick(target) {
            let r = WallLinkSim(geometry: g, bytesPerSecond: baud / 10).run(e.make, seconds: seconds, fps: fps)
            print(e.id)
            for (i, id) in g.boards.enumerated() {
                let b = r.boards[id]!
                let flag = b.repaint > 45_000 || b.bytesPerSecond > 30_000 ? "  OVER BUDGET" : ""
                print(String(format: "  board %d: repaint %.1f KB exact, %.1f KB with JPEG; steady %.1f KB/s (%d%% of the link), largest frame %.1f KB%@",
                             i + 1, Double(b.repaintExact) / 1000, Double(b.repaint) / 1000, b.bytesPerSecond / 1000,
                             Int(b.bytesPerSecond * 100 / (baud / 10)), Double(b.largest) / 1000, flag))
            }
            print(String(format: "  wall: %.1f frames/s in step (asked for %.0f), slowest board's transfer %.0f ms a frame on average",
                         r.framesPerSecond, fps, r.meanSlowest * 1000))
        }

    default:
        fail(wallUsage)
    }
}

/// The link side of a wall: one encoder per board, and the wall's rule that
/// frame N+1 starts when every board has drawn frame N.
struct WallLinkSim {
    struct Board {
        var repaint = 0
        var repaintExact = 0
        var bytes = 0
        var largest = 0
        var bytesPerSecond = 0.0
    }

    struct Result {
        var boards: [String: Board] = [:]
        var frames = 0
        var framesPerSecond = 0.0
        var meanSlowest = 0.0
    }

    let geometry: WallGeometry
    let bytesPerSecond: Double
    var turnaround = 0.004

    func run(_ make: () -> WallScreen, seconds: Double, fps: Double) -> Result {
        let page = WallSimPage(make, geometry: geometry)
        let ids = geometry.boards
        var encoders: [String: FrameEncoder] = [:]
        var result = Result()
        for id in ids {
            let e = FrameEncoder()
            e.allowJPEG = true
            encoders[id] = e
            result.boards[id] = Board()
        }
        var t = 0.0
        var slowestSum = 0.0
        var seq: UInt16 = 0
        var first = true
        while t < seconds {
            guard page.deck.needsFrame(at: t) || first else { t += 1 / fps; continue }
            let wall = page.render(at: t)
            seq &+= 1
            var slowest = 0.0
            for id in ids {
                guard let part = geometry.cut(wall, for: id), let frame = encoders[id]!.encodeFrame(part, seq: seq, time: t) else { continue }
                let n = frame.bytes.count
                var b = result.boards[id]!
                if first {
                    b.repaint = n
                    b.repaintExact = FrameEncoder.encodedSize(of: part)
                } else {
                    b.bytes += n
                }
                b.largest = max(b.largest, n)
                result.boards[id] = b
                encoders[id]!.noteDelivered(frame, seconds: Double(n) / bytesPerSecond + turnaround)
                slowest = max(slowest, Double(n) / bytesPerSecond + turnaround)
            }
            if !first {
                result.frames += 1
                slowestSum += slowest
            }
            first = false
            t += max(slowest, 1 / fps)
        }
        for id in ids { result.boards[id]!.bytesPerSecond = Double(result.boards[id]!.bytes) / seconds }
        result.framesPerSecond = Double(result.frames) / seconds
        result.meanSlowest = result.frames > 0 ? slowestSum / Double(result.frames) : 0
        return result
    }
}
