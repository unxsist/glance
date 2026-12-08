import Foundation
import GlanceControl
import GlanceCore
import GlanceScreens

/// The wall over the control API (see docs/wall.md):
///
///   GET    /v1/wall                    the wall as arranged, and what it shows
///   PUT    /v1/wall                    arrange: {"rows": [[id, ...], ...]} or
///                                      {"boards": [id, ...], "columns": N}, plus
///                                      any settings below
///   PATCH  /v1/wall                    change settings: spacing {x, y} (mm),
///                                      pages, pinned, together, sync
///   DELETE /v1/wall                    no wall: every board on its own
///   POST   /v1/wall/arrange            arrange by touch {boards?, columns?}
///   DELETE /v1/wall/arrange            stop arranging
///   POST   /v1/wall/identify           show names and places {seconds?}
///   POST   /v1/wall/page               {"page": id | "next" | "prev" | "split"}
///   GET    /v1/wall/screenshot         PNG ?scale=1..4&bezels=0|1&from=board
///
/// and the board name `wall` in the board routes, so `glancectl ... --board
/// wall` works: video (frame, status, stop), screenshot, page and touch
/// (x, y on the wall canvas).
extension GlanceEngine {
    func wallRoutes(then next: (@Sendable (HTTPRequest, Bool) -> HTTPResponse?)?) -> @Sendable (HTTPRequest, Bool) -> HTTPResponse? {
        return { [weak self] request, authorized in
            guard let self else { return next?(request, authorized) }
            let s = request.segments
            // Touches on a wall board go the way a finger's do, so the wall sees them.
            if s.count == 4, s[0] == "v1", s[1] == "boards", s[2] != "wall", s[3] == "touch" || s[3] == "tap", request.method == "POST", authorized,
               let id = try? WallRoutes.resolve(s[2], self), self.wallTakesTouches(id) {
                do {
                    return .json(try WallRoutes.boardTouch(id, try WallRoutes.body(request), self))
                } catch let error as ControlError {
                    return .error(error.status, error.message, extra: error.extra)
                } catch {
                    return .error(400, "\(error)")
                }
            }
            let isWall = (s.count >= 2 && s[0] == "v1" && s[1] == "wall") || (s.count >= 4 && s[0] == "v1" && s[1] == "boards" && s[2] == "wall")
            guard isWall else { return next?(request, authorized) }
            guard authorized else {
                var response = HTTPResponse.error(401, "missing or wrong bearer token")
                response.headers.append(("WWW-Authenticate", "Bearer realm=\"glance\""))
                return response
            }
            do {
                return try WallRoutes.handle(request, engine: self)
            } catch let error as ControlError {
                return .error(error.status, error.message, extra: error.extra)
            } catch {
                return .error(400, "\(error)")
            }
        }
    }
}

enum WallRoutes {
    static func handle(_ r: HTTPRequest, engine: GlanceEngine) throws -> HTTPResponse {
        let s = Array(r.segments.dropFirst(2))
        if r.segments[1] == "boards" { return try boardRoute(r, Array(s.dropFirst()), engine) }
        switch (r.method, s.first ?? "") {
        case ("GET", ""):
            return .json(.object([("wall", engine.wall.map(json) ?? .null), ("pages", .array(engine.wallPages.map(pageJSON)))]))
        case ("PUT", ""):
            let settings = try parseSettings(try body(r), base: nil, engine: engine)
            engine.setWall(settings)
            return .json(.object([("wall", settings.json)]))
        case ("PATCH", ""):
            guard let current = engine.wall?.settings else { throw ControlError(404, "no wall; PUT /v1/wall to arrange one") }
            let settings = try parseSettings(try body(r), base: current, engine: engine)
            engine.setWall(settings)
            return .json(.object([("wall", settings.json)]))
        case ("DELETE", ""):
            engine.setWall(nil)
            return .json(.object([("wall", .null)]))
        case ("POST", "arrange"):
            let b = try body(r)
            let boards = b["boards"]?.array?.compactMap(\.string)
            let resolved = try boards.map { try $0.map { try resolve($0, engine) } }
            engine.arrangeWall(boards: resolved, columns: b["columns"]?.int)
            return .json(.object([("arranging", .bool(true)), ("hint", .string("tap the boards from left to right, top row first"))]))
        case ("DELETE", "arrange"):
            engine.cancelArranging()
            return .json(.object([("arranging", .bool(false))]))
        case ("POST", "identify"):
            let seconds = try body(r)["seconds"]?.double ?? 6
            engine.identifyBoards(seconds: max(1, min(60, seconds)))
            return .json(.object([("identifying", .number(seconds))]))
        case ("POST", "page"), ("PUT", "page"):
            guard let page = try body(r)["page"]?.string ?? r.query["page"] else { throw ControlError(400, "missing page") }
            return try showPage(page, engine)
        case ("GET", "screenshot"):
            return try screenshot(r, engine, bezels: r.query["bezels"] != "0")
        default:
            throw ControlError(404, "unknown wall endpoint \(r.method) \(r.path)")
        }
    }

    /// `/v1/boards/wall/...`
    static func boardRoute(_ r: HTTPRequest, _ s: [String], _ engine: GlanceEngine) throws -> HTTPResponse {
        guard engine.wall != nil else { throw ControlError(404, "no wall; arrange one with `glancectl wall set` or PUT /v1/wall") }
        switch (r.method, s.joined(separator: "/")) {
        case ("POST", "video/frame"):
            let frame = try videoFrame(r)
            guard let status = engine.showWallVideoFrame(frame, focus: r.query["focus"] != "0") else { throw ControlError(404, "no wall") }
            return .json(videoJSON(status))
        case ("GET", "video"):
            guard let status = engine.wallVideoStatus() else { throw ControlError(404, "no wall") }
            return .json(videoJSON(status))
        case ("DELETE", "video"):
            engine.stopWallVideo()
            return .json(.object([("board", .string("wall")), ("stopped", .bool(true))]))
        case ("GET", "screenshot"):
            return try screenshot(r, engine, bezels: r.query["bezels"] == "1")
        case ("POST", "page"):
            guard let page = try body(r)["page"]?.string ?? r.query["page"] else { throw ControlError(400, "missing page") }
            return try showPage(page, engine)
        case ("POST", "touch"), ("POST", "tap"):
            return .json(try touch(try body(r), engine))
        default:
            throw ControlError(404, "the wall has no \(r.method) \(s.joined(separator: "/"))")
        }
    }

    // MARK: Pieces

    static func body(_ r: HTTPRequest) throws -> GlanceControl.JSONValue {
        if r.body.isEmpty { return .object([:]) }
        let json = try GlanceControl.JSONValue.parse(r.body)
        guard json.object != nil else { throw ControlError(400, "expected a JSON object body") }
        return json
    }

    static func resolve(_ name: String, _ engine: GlanceEngine) throws -> String {
        let boards = engine.boards
        if let b = boards.first(where: { $0.id == name }) ?? boards.first(where: { $0.name.lowercased() == name.lowercased() }) { return b.id }
        if let n = Int(name), n >= 1, n <= boards.count { return boards[n - 1].id }
        throw ControlError(404, "no board \"\(name)\"", extra: ["boards": .array(boards.map { .string($0.id) })])
    }

    /// Settings from a PUT or PATCH body; board names are resolved to ids.
    static func parseSettings(_ b: GlanceControl.JSONValue, base: WallSettings?, engine: GlanceEngine) throws -> WallSettings {
        var o = base?.json.object ?? [:]
        for (k, v) in b.object ?? [:] where k != "boards" && k != "columns" { o[k] = v }
        if let list = b["boards"]?.array?.compactMap(\.string) {
            let ids = try list.map { try resolve($0, engine) }
            let cols = max(1, b["columns"]?.int ?? ids.count)
            o["rows"] = .array(stride(from: 0, to: ids.count, by: cols).map { start in
                .array(ids[start..<min(ids.count, start + cols)].map { .string($0) })
            })
        } else if let rows = b["rows"]?.array {
            o["rows"] = .array(try rows.map { row in
                .array(try (row.array ?? []).map { cell in
                    guard let name = cell.string, !name.isEmpty else { return .null }
                    return .string(try resolve(name, engine))
                })
            })
        }
        if let pinned = b["pinned"]?.array?.compactMap(\.string) { o["pinned"] = .array(try pinned.map { .string(try resolve($0, engine)) }) }
        if let sp = b["spacing"], let x = sp.double { o["spacing"] = .object(["x": .number(x), "y": .number(x)]) }
        else if let sp = b["spacing"]?.object, let old = o["spacing"]?.object { o["spacing"] = .object(old.merging(sp) { $1 }) }
        guard let settings = WallSettings(json: .object(o)) else { throw ControlError(400, "a wall needs rows (or boards)") }
        guard settings.boardIDs.count >= 2 else { throw ControlError(400, "a wall needs at least two boards") }
        guard Set(settings.boardIDs).count == settings.boardIDs.count else { throw ControlError(400, "a board can only be in the wall once") }
        guard (-30...200).contains(settings.spacingX), (-30...200).contains(settings.spacingY) else { throw ControlError(400, "spacing is -30 to 200 mm") }
        let known = Set(WallSettings.defaultPages + engine.wallPages.map(\.id) + [WallAlignScreen.pageID])
        if let unknown = settings.pageIDs.first(where: { !known.contains($0) }) { throw ControlError(400, "no wall page \"\(unknown)\"") }
        return settings
    }

    static func showPage(_ page: String, _ engine: GlanceEngine) throws -> HTTPResponse {
        guard engine.showWallPage(page) else {
            throw ControlError(404, "no wall page \"\(page)\"", extra: ["pages": .array((engine.wall?.pages ?? []).map { .string($0) })])
        }
        Thread.sleep(forTimeInterval: 0.02)
        return .json(.object([("board", .string("wall")), ("page", .string(engine.wall?.page ?? page))]))
    }

    static func screenshot(_ r: HTTPRequest, _ engine: GlanceEngine, bezels: Bool) throws -> HTTPResponse {
        // Let a page slide finish.
        Thread.sleep(forTimeInterval: 0.05)
        let scale = Int(r.query["scale"] ?? "1") ?? 1
        guard let picture = engine.wallPicture(scale: scale, bezels: bezels, fromBoards: r.query["from"] == "board") else {
            throw ControlError(404, "no wall")
        }
        return HTTPResponse(status: 200, headers: [("Content-Type", "image/png")], body: PNG.encode(picture))
    }

    /// A gesture at a point on the wall canvas goes to the board under it.
    static func touch(_ b: GlanceControl.JSONValue, _ engine: GlanceEngine) throws -> GlanceControl.JSONValue {
        guard let wall = engine.wall else { throw ControlError(404, "no wall") }
        let gesture = b["gesture"]?.string ?? (b["long"]?.bool == true ? "long" : "tap")
        let x = b["x"]?.int ?? wall.width / 2, y = b["y"]?.int ?? wall.height / 2
        let geometry = WallGeometry(wall.settings.layout(flipped: Set(wall.boards.filter(\.flipped).map(\.id))))
        // Behind a bezel: the nearest picture.
        let hit = geometry.toBoard(Point(x, y)) ?? geometry.boards.compactMap { id -> (String, Point, Int)? in
            guard let r = geometry.screens[id] else { return nil }
            let px = min(max(x, r.x), r.maxX - 1), py = min(max(y, r.y), r.maxY - 1)
            return (id, Point(px - r.x, py - r.y), abs(px - x) + abs(py - y))
        }.min { $0.2 < $1.2 }.map { ($0.0, $0.1) }
        guard let (board, p) = hit else { throw ControlError(400, "x, y are not on the wall") }
        try inject(gesture, at: p, on: board, b, engine)
        return .object([("board", .string("wall")), ("on", .string(board)), ("gesture", .string(gesture)),
                        ("x", .number(Double(p.x))), ("y", .number(Double(p.y))), ("page", .string(engine.wall?.page ?? ""))])
    }

    /// A gesture on one board of the wall (board coordinates).
    static func boardTouch(_ board: String, _ b: GlanceControl.JSONValue, _ engine: GlanceEngine) throws -> GlanceControl.JSONValue {
        let gesture = b["gesture"]?.string ?? (b["long"]?.bool == true ? "long" : "tap")
        let x = b["x"]?.int ?? Display.width / 2, y = b["y"]?.int ?? Display.height / 2
        guard (0..<Display.width).contains(x), (0..<Display.height).contains(y) else {
            throw ControlError(400, "x, y must be on the \(Display.width)x\(Display.height) screen")
        }
        try inject(gesture, at: Point(x, y), on: board, b, engine)
        return .object([("board", .string(board)), ("gesture", .string(gesture)), ("x", .number(Double(x))), ("y", .number(Double(y))),
                        ("page", engine.board(board)?.page.map { .string($0) } ?? .null)])
    }

    static func inject(_ gesture: String, at p: Point, on board: String, _ b: GlanceControl.JSONValue, _ engine: GlanceEngine) throws {
        switch gesture {
        case "tap":
            engine.tap(board, at: p)
        case "long", "longpress", "long-press":
            engine.touch(board, .down, at: p)
            Thread.sleep(forTimeInterval: GestureRecognizer.longPressTime + 0.1)
            engine.touch(board, .move, at: p)
            engine.touch(board, .up, at: p)
        case "swipe":
            let d = 80
            let to: Point
            switch b["direction"]?.string ?? "left" {
            case "up": to = Point(p.x, p.y - d)
            case "down": to = Point(p.x, p.y + d)
            case "left": to = Point(p.x - d, p.y)
            case "right": to = Point(p.x + d, p.y)
            default: throw ControlError(400, "direction must be up, down, left or right")
            }
            engine.touch(board, .down, at: p)
            Thread.sleep(forTimeInterval: 0.05)
            engine.touch(board, .move, at: to)
            Thread.sleep(forTimeInterval: 0.03)
            engine.touch(board, .up, at: to)
        default:
            throw ControlError(400, "gesture must be tap, long or swipe")
        }
        // Touches travel through the board's link; let them land.
        Thread.sleep(forTimeInterval: 0.25)
    }

    static func videoFrame(_ r: HTTPRequest) throws -> Bitmap {
        guard let w = Int(r.query["w"] ?? ""), let h = Int(r.query["h"] ?? ""), w > 0, h > 0, w <= 3840, h <= 2160 else {
            throw ControlError(400, "w (1...3840) and h (1...2160) are required")
        }
        let format = r.query["format"] ?? "rgb24"
        let bpp = format == "rgba" ? 4 : format == "rgb24" ? 3 : 0
        guard bpp > 0 else { throw ControlError(400, "format is rgb24 or rgba") }
        guard r.body.count == w * h * bpp else { throw ControlError(400, "expected \(w * h * bpp) bytes for \(w)x\(h) \(format), got \(r.body.count)") }
        var px = [UInt32](repeating: 0xFF, count: w * h)
        r.body.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0..<(w * h) {
                let o = i * bpp
                px[i] = UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | 0xFF
            }
        }
        return Bitmap(width: w, height: h, pixels: px)
    }

    static func videoJSON(_ s: WallVideoStatus) -> GlanceControl.JSONValue {
        .object([("board", .string("wall")), ("visible", .bool(s.visible)), ("width", .number(Double(s.width))),
                 ("height", .number(Double(s.height))), ("linkFPS", s.linkFPS.map { .number(($0 * 10).rounded() / 10) } ?? .null),
                 ("frames", .number(Double(s.frames)))])
    }

    static func pageJSON(_ p: PageInfo) -> GlanceControl.JSONValue {
        .object([("id", .string(p.id)), ("name", .string(p.name)), ("summary", .string(p.summary))])
    }

    /// The wall as JSON (the control API and the studio share it).
    static func json(_ w: WallSnapshot) -> GlanceControl.JSONValue {
        func ms(_ v: Double) -> GlanceControl.JSONValue { .number((v * 10).rounded() / 10) }
        let boards: [GlanceControl.JSONValue] = w.boards.map { b in
            .object([
                ("id", .string(b.id)), ("name", .string(b.name)), ("column", .number(Double(b.column))), ("row", .number(Double(b.row))),
                ("flipped", .bool(b.flipped)), ("pinned", .bool(b.pinned)), ("live", .bool(b.status == .live)), ("role", .string(b.role)),
                ("page", b.page.map { .string($0) } ?? .null),
                ("rect", .object(["x": .number(Double(b.rect.x)), "y": .number(Double(b.rect.y)), "w": .number(Double(b.rect.w)), "h": .number(Double(b.rect.h))])),
                ("outline", .object(["x": .number((b.outlineX * 10).rounded() / 10), "y": .number((b.outlineY * 10).rounded() / 10)])),
            ])
        }
        let sync = w.sync
        return .object([
            ("mode", .string(w.mode)), ("page", .string(w.page)), ("pages", .array(w.pages.map { .string($0) })),
            ("width", .number(Double(w.width))), ("height", .number(Double(w.height))),
            ("columns", .number(Double(w.columns))), ("rows", .number(Double(w.rows))),
            ("gap", .object([("x", w.gapX.map { .number(Double($0)) } ?? .null), ("y", w.gapY.map { .number(Double($0)) } ?? .null)])),
            ("boards", .array(boards)),
            ("settings", w.settings.json),
            ("sync", .object([
                ("mode", .string(w.settings.sync.rawValue)), ("frames", .number(Double(sync.frames))), ("stragglers", .number(Double(sync.stragglers))),
                ("fps", ms(sync.framesPerSecond)), ("skewMedianMs", ms(sync.skewMedian)), ("skew95Ms", ms(sync.skew95)),
                ("skewMaxMs", ms(sync.skewMax)), ("framesApart", .number(Double(sync.framesApart))),
                ("latencyMs", .object(sync.latency.mapValues { .number($0) })),
            ])),
            ("arranging", w.arrangeOrder.map { order in
                .object([("order", .array(order.map { .string($0) })), ("boards", .array((w.arrangeBoards ?? []).map { .string($0) }))])
            } ?? .null),
        ])
    }
}
