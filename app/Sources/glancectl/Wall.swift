import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceControl

// glancectl wall: several boards as one wall. See docs/wall.md.

let wallUsage = """
      wall [--json]                        the wall: boards in place, page, step-keeping
      wall set BOARD BOARD ... [--columns N] [--spacing MM]
                                           make a wall of these boards, left to right, top row first
      wall arrange [BOARD ...] [--columns N]
                                           every board shows TAP: tap them left to right to set the order
      wall identify [--seconds S]          every board shows its name and place
      wall page PAGE|next|prev|split       what the whole wall shows
      wall spacing X [Y]                   mm between neighbouring boards (edge to edge)
      wall pin|unpin BOARD                 a pinned board keeps its own pages
      wall pages ID,ID,...                 the wall's pages (glancectl wall --json lists them)
      wall sync barrier|aligned            how the boards are kept in step
      wall shot [--out FILE] [--scale N] [--bare]
                                           the whole wall as one PNG, in bezels unless --bare
      wall off                             no wall: every board on its own
      Also --board wall for screenshot, play, page, tap X Y (wall pixels) and swipe.
    """

func wallCommand() {
    let sub = optionalPositional() ?? "show"
    switch sub {
    case "show", "status":
        let json = flag("--json")
        finishArgs()
        let r = call("GET", "/v1/wall")
        if json { print(r.serialized()); return }
        printWall(r)
    case "set":
        let columns = option("--columns").flatMap(Int.init)
        let spacing = option("--spacing").flatMap(Double.init)
        var boards: [String] = []
        while let b = optionalPositional() { boards.append(b) }
        finishArgs()
        guard boards.count >= 2 else { fail("a wall needs at least two boards") }
        var body: [(String, JSONValue?)] = [("boards", .array(boards.map { .string($0) }))]
        if let columns { body.append(("columns", JSONValue(columns))) }
        if let spacing { body.append(("spacing", .number(spacing))) }
        _ = call("PUT", "/v1/wall", .object(body))
        usleep(150_000)
        printWall(call("GET", "/v1/wall"))
    case "arrange":
        let columns = option("--columns").flatMap(Int.init)
        let cancel = flag("--cancel")
        var boards: [String] = []
        while let b = optionalPositional() { boards.append(b) }
        finishArgs()
        if cancel {
            _ = call("DELETE", "/v1/wall/arrange")
            print("stopped arranging")
            return
        }
        var body: [(String, JSONValue?)] = []
        if !boards.isEmpty { body.append(("boards", .array(boards.map { .string($0) }))) }
        if let columns { body.append(("columns", JSONValue(columns))) }
        let r = call("POST", "/v1/wall/arrange", .object(body))
        print(r["hint"]?.string ?? "arranging")
    case "identify":
        let seconds = option("--seconds").flatMap(Double.init) ?? 6
        finishArgs()
        _ = call("POST", "/v1/wall/identify", ["seconds": .number(seconds)])
        print("boards show their names for \(Int(seconds)) s")
    case "page":
        let page = positional("PAGE")
        finishArgs()
        let r = call("POST", "/v1/wall/page", ["page": .string(page)])
        print(r["page"]?.string ?? page)
    case "spacing":
        let x = Double(positional("X")) ?? 0
        let y = optionalPositional().flatMap(Double.init) ?? x
        finishArgs()
        _ = call("PATCH", "/v1/wall", ["spacing": ["x": .number(x), "y": .number(y)]])
        print(String(format: "spacing %.1f x %.1f mm", x, y))
    case "pin", "unpin":
        let board = positional("BOARD")
        finishArgs()
        let current = call("GET", "/v1/wall")
        let boards = current["wall"]?["boards"]?.array ?? []
        guard let id = boards.first(where: { $0["id"]?.string == board || $0["name"]?.string?.lowercased() == board.lowercased() })?["id"]?.string else {
            fail("\(board) is not in the wall")
        }
        var pinned = Set(boards.filter { $0["pinned"]?.bool == true }.compactMap { $0["id"]?.string })
        if sub == "pin" { pinned.insert(id) } else { pinned.remove(id) }
        _ = call("PATCH", "/v1/wall", ["pinned": .array(pinned.sorted().map { .string($0) })])
        print("\(board) \(sub == "pin" ? "pinned" : "back in the wall")")
    case "pages":
        let list = positional("PAGES").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        finishArgs()
        _ = call("PATCH", "/v1/wall", ["pages": .array(list.map { .string($0) })])
        print(list.joined(separator: ", "))
    case "sync":
        let mode = positional("barrier|aligned")
        finishArgs()
        _ = call("PATCH", "/v1/wall", ["sync": .string(mode)])
        print("sync \(mode)")
    case "shot", "screenshot":
        let scale = option("--scale") ?? "1"
        let out = option("--out") ?? "glance-wall.png"
        let bare = flag("--bare")
        finishArgs()
        do {
            let c = client()
            let reply = try c.http.send("GET", "/v1/wall/screenshot?scale=\(scale)&bezels=\(bare ? 0 : 1)",
                                        headers: ["Authorization": "Bearer \(c.token)"], body: Data(), timeout: 20)
            guard reply.status == 200 else { fail(reply.json?["error"]?.string ?? "HTTP \(reply.status)") }
            try reply.body.write(to: URL(fileURLWithPath: out))
            print(out)
        } catch {
            fail("\(error)")
        }
    case "off", "remove":
        finishArgs()
        _ = call("DELETE", "/v1/wall")
        print("no wall; every board on its own")
    case "help":
        print(wallUsage)
    default:
        fail("unknown wall command \(sub)\n\n\(wallUsage)")
    }
}

private func printWall(_ r: JSONValue) {
    guard let w = r["wall"], w != .null else {
        print("no wall. Make one: glancectl wall set BOARD BOARD ..., or glancectl wall arrange")
        return
    }
    let gap = w["gap"]?["x"]?.int.map { ", \($0) px between pictures" } ?? ""
    print("wall \(w["columns"]?.int ?? 0)x\(w["rows"]?.int ?? 0), \(w["width"]?.int ?? 0)x\(w["height"]?.int ?? 0) px\(gap)")
    print("showing \(w["page"]?.string ?? "-") (\(w["mode"]?.string ?? "-")); pages: " + (w["pages"]?.array ?? []).compactMap(\.string).joined(separator: ", "))
    for b in w["boards"]?.array ?? [] {
        let place = "row \((b["row"]?.int ?? 0) + 1) col \((b["column"]?.int ?? 0) + 1)"
        let flags = [b["flipped"]?.bool == true ? "flipped" : nil, b["pinned"]?.bool == true ? "pinned" : nil].compactMap { $0 }
        let name = b["name"]?.string ?? ""
        let pad = String(repeating: " ", count: max(1, 14 - name.count))
        print("  \(name)\(pad)\(place)  \(b["role"]?.string ?? "")\(b["page"]?.string.map { " (\($0))" } ?? "")\(flags.isEmpty ? "" : "  " + flags.joined(separator: ", "))")
    }
    if let s = w["sync"], (s["frames"]?.int ?? 0) > 0 {
        print(String(format: "in step (%@): %.1f fps, skew median %.1f ms, p95 %.1f ms, max %.1f ms, at most %d frame(s) apart",
                     s["mode"]?.string ?? "-", s["fps"]?.double ?? 0, s["skewMedianMs"]?.double ?? 0, s["skew95Ms"]?.double ?? 0,
                     s["skewMaxMs"]?.double ?? 0, s["framesApart"]?.int ?? 0))
    }
    if let a = w["arranging"], a != .null {
        print("arranging: \((a["order"]?.array ?? []).count) of \((a["boards"]?.array ?? []).count) boards tapped")
    }
}
