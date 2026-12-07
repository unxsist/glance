import Foundation
import GlanceCore

/// An error the API reports to the caller as `{"error": message}`.
public struct ControlError: Error, CustomStringConvertible {
    public var status: Int
    public var message: String
    public var extra: [String: JSONValue]

    public init(_ status: Int, _ message: String, extra: [String: JSONValue] = [:]) {
        self.status = status
        self.message = message
        self.extra = extra
    }

    public var description: String { message }
}

/// The agent-facing logic: cards, drawings, questions, screenshots and page
/// switching, on top of any `ControlHub`. Transport-free: `handle(_:)` maps an
/// `HTTPRequest` to an `HTTPResponse`, and the typed methods below it are what
/// the app or tests can call directly.
public final class ControlCenter {
    public let hub: ControlHub
    /// Longest an `ask` may wait, in seconds.
    public static let maxAskTimeout = 3600.0
    public static let defaultAskTimeout = 120.0

    /// The agent pages of one board.
    public final class BoardScreens {
        public let feed = AgentFeed()
        public let feedScreen: AgentFeedScreen
        public let canvasScreen = AgentCanvasScreen()
        init() { feedScreen = AgentFeedScreen(feed: feed) }
        public var screens: [Screen] { [feedScreen, canvasScreen] }
    }

    /// A question an agent is waiting on.
    final class Question {
        let id: String
        let board: String
        let options: [String]
        let prompt: String
        var expires: Date
        var answer: Int?
        var status = "pending"  // pending, answered, dismissed, timeout
        var resolvedAt: Date?
        init(id: String, board: String, prompt: String, options: [String], expires: Date) {
            self.id = id
            self.board = board
            self.prompt = prompt
            self.options = options
            self.expires = expires
        }
    }

    private let lock = NSCondition()
    private var screens: [String: BoardScreens] = [:]
    private var questions: [String: Question] = [:]
    private var lastPageSwitch: [String: Date] = [:]
    private var counter = 0
    private var sweeper: Thread?
    private var stopped = false

    public init(hub: ControlHub) {
        self.hub = hub
        let t = Thread { [weak self] in
            while true {
                // Hold the center only while sweeping, so it can deinit between sweeps.
                do {
                    guard let center = self, !center.isStopped else { return }
                    center.sweep()
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        t.name = "glance-control-sweeper"
        t.start()
        sweeper = t
    }

    deinit { stop() }

    /// Stops the background expiry sweep. Pending asks resolve as timeouts.
    public func stop() {
        lock.lock()
        stopped = true
        lock.broadcast()
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    // MARK: Boards and screens

    /// The agent pages for a board. The app may place them in its deck
    /// itself; otherwise they are appended the first time an agent uses the board.
    public func screens(for board: String) -> BoardScreens {
        lock.lock()
        defer { lock.unlock() }
        if let s = screens[board] { return s }
        let s = BoardScreens()
        s.feed.onAnswer = { [weak self] id, option in self?.resolve(id, option: option, status: option == nil ? "dismissed" : "answered") }
        screens[board] = s
        return s
    }

    func nextID(_ prefix: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        counter += 1
        return "\(prefix)-\(counter)-\(String(UInt32.random(in: 0...0xFFFF), radix: 16))"
    }

    /// Resolves a board name, id or nil (the first board) to a board id.
    public func resolveBoard(_ name: String?) throws -> String {
        let boards = hub.boards()
        guard !boards.isEmpty else { throw ControlError(503, "no boards connected") }
        guard let name, !name.isEmpty, name != "default" else { return boards[0].id }
        if let b = boards.first(where: { $0.id == name }) ?? boards.first(where: { $0.name.lowercased() == name.lowercased() }) { return b.id }
        if let n = Int(name), n >= 1, n <= boards.count { return boards[n - 1].id }
        throw ControlError(404, "no board \"\(name)\"", extra: ["boards": .array(boards.map { .string($0.id) })])
    }

    /// Runs `body` on the board's deck with the agent pages installed.
    @discardableResult
    func onBoard<T>(_ board: String, focus: String? = nil, _ body: (Deck, BoardScreens) throws -> T) throws -> T {
        let s = screens(for: board)
        let time = hub.time
        var switched = false
        let result: T? = try hub.withDeck(board) { deck in
            if !deck.screens.contains(where: { $0.id == AgentFeedScreen.screenID }) {
                deck.setScreens(deck.screens + s.screens)
            }
            let value = try body(deck, s)
            if let focus, deck.current?.id != focus {
                deck.show(focus, at: time)
                switched = true
            }
            deck.invalidate()
            return value
        }
        guard let result else { throw ControlError(404, "no board \"\(board)\"") }
        if switched { notePageSwitch(board) }
        hub.requestRedraw(board)
        return result
    }

    private func notePageSwitch(_ board: String) {
        lock.lock()
        lastPageSwitch[board] = Date()
        lock.unlock()
    }

    public func boardsJSON() -> JSONValue {
        let list: [JSONValue] = hub.boards().map { info in
            let pending = pendingCount(info.id)
            let deckInfo: JSONValue? = hub.withDeck(info.id) { deck in
                .object([
                    ("page", deck.current.map { .string($0.id) }),
                    ("pages", .array(deck.screens.map { .object(["id": .string($0.id), "title": .string($0.title)]) })),
                ])
            }
            var o: [String: JSONValue] = [
                "id": .string(info.id), "name": .string(info.name), "connected": .bool(info.connected),
                "width": JSONValue(Display.width), "height": JSONValue(Display.height),
                "touch": .bool(true), "cards": JSONValue(screens(for: info.id).feedCount(hub, info.id)),
                "pendingQuestions": JSONValue(pending),
            ]
            if let d = deckInfo?.object { o.merge(d) { a, _ in a } }
            return .object(o)
        }
        return ["boards": .array(list)]
    }

    // MARK: Cards

    /// Creates a card, or updates it when `id` names an existing one.
    public func pushCard(_ json: JSONValue, kind defaultKind: Card.Kind? = nil) throws -> JSONValue {
        guard json.object != nil else { throw ControlError(400, "expected a JSON object") }
        let board = try resolveBoard(json["board"]?.string)
        var issues: [String] = []
        let kindName = json["kind"]?.string ?? json["type"]?.string
        var kind = defaultKind
        if let kindName {
            guard let k = Card.Kind(rawValue: kindName.lowercased()) ?? (kindName.lowercased() == "chart" ? .metric : nil) else {
                throw ControlError(400, "unknown kind \"\(kindName)\"; use notification, progress, metric, image or question (POST /v1/ask)")
            }
            kind = k
        }
        if kind == .question { throw ControlError(400, "questions go through POST /v1/ask so the answer can be returned") }
        let requestedID = json["id"]?.string.map { String($0.prefix(64)) }
        let focus = json["focus"]?.bool == true ? AgentFeedScreen.screenID : nil

        let card: Card = try onBoard(board, focus: focus) { _, s in
            var card: Card
            if let requestedID, let existing = s.feed.card(requestedID) {
                card = existing
                if let kind, kind != existing.kind { card.kind = kind }
            } else {
                guard let kind = kind ?? (json["value"] != nil || json["indeterminate"] != nil ? .progress : .notification) as Card.Kind? else {
                    throw ControlError(400, "missing kind")
                }
                if json["title"]?.string == nil, json["body"]?.string == nil, json["message"]?.string == nil, kind != .image {
                    throw ControlError(400, "a card needs a title")
                }
                card = Card(id: requestedID ?? nextID("card"), kind: kind, title: "")
                if kind == .progress { card.value = 0 }
            }
            card.apply(json, issues: &issues)
            if card.title.isEmpty { card.title = card.body ?? card.kind.rawValue.uppercased(); if card.body == card.title { card.body = nil } }
            if card.kind == .image, let image = try imageFrom(json, issues: &issues) { card.image = image }
            if card.kind == .image, card.image == nil { throw ControlError(400, "an image card needs png (base64 PNG data)") }
            card.updated = Date()
            s.feed.upsert(card)
            return card
        }
        return .object([("board", .string(board)), ("card", card.json), ("issues", issues.isEmpty ? nil : .array(issues.map { .string($0) }))])
    }

    /// Changes fields of an existing card.
    public func updateCard(_ id: String, _ json: JSONValue) throws -> JSONValue {
        let board = try boardOfCard(id, hint: json["board"]?.string)
        var o = json.object ?? [:]
        o["id"] = .string(id)
        o["board"] = .string(board)
        return try pushCard(.object(o))
    }

    public func dismissCard(_ id: String, board hint: String?) throws -> JSONValue {
        let board = try boardOfCard(id, hint: hint)
        let removed: Card? = try onBoard(board) { _, s in s.feed.remove(id) }
        if removed?.kind == .question { resolve(id, option: nil, status: "dismissed") }
        return ["dismissed": .string(id), "board": .string(board)]
    }

    public func clearCards(board hint: String?) throws -> JSONValue {
        let board = try resolveBoard(hint)
        let ids: [String] = try onBoard(board) { _, s in
            let ids = s.feed.cards.filter { $0.kind == .question }.map(\.id)
            s.feed.removeAll()
            return ids
        }
        for id in ids { resolve(id, option: nil, status: "dismissed") }
        return ["cleared": .string(board)]
    }

    public func listCards(board hint: String?) throws -> JSONValue {
        let board = try resolveBoard(hint)
        let cards: [Card] = try onBoard(board) { _, s in s.feed.cards }
        return ["board": .string(board), "cards": .array(cards.map(\.json))]
    }

    private func boardOfCard(_ id: String, hint: String?) throws -> String {
        if let hint { return try resolveBoard(hint) }
        for info in hub.boards() {
            let has: Bool = hub.withDeck(info.id) { _ in screens(for: info.id).feed.card(id) != nil } ?? false
            if has { return info.id }
        }
        throw ControlError(404, "no card \"\(id)\"")
    }

    private func imageFrom(_ json: JSONValue, issues: inout [String]) throws -> Bitmap? {
        guard var b64 = (json["png"] ?? json["data"] ?? json["image"])?.string else { return nil }
        if b64.hasPrefix("data:"), let comma = b64.firstIndex(of: ",") { b64 = String(b64[b64.index(after: comma)...]) }
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { throw ControlError(400, "png is not valid base64") }
        do {
            // Keep at most screen size in memory; drawing fits it to the card.
            return try Bitmap(png: data).fitted(width: Display.width, height: Display.height)
        } catch {
            throw ControlError(400, "\(error)")
        }
    }

    // MARK: Drawing

    public func draw(_ json: JSONValue) throws -> JSONValue {
        let board = try resolveBoard(json["board"]?.string)
        let program = DrawProgram.parse(json)
        if program.commands.isEmpty {
            throw ControlError(400, "nothing to draw", extra: ["issues": .array(program.issues.map(\.json))])
        }
        let focus = json["focus"]?.bool == false ? nil : AgentCanvasScreen.screenID
        let theme = hub.withDeck(board) { $0.theme } ?? .neon
        let runtime: [DrawIssue] = try onBoard(board, focus: focus) { _, s in
            s.canvasScreen.show(program, source: json["source"]?.string, context: RenderContext(time: hub.time, theme: theme))
        }
        let issues = program.issues + runtime
        return .object([
            ("board", .string(board)), ("drawn", JSONValue(program.commands.count - (runtime.isEmpty ? 0 : 1))),
            ("ok", .bool(issues.isEmpty)), ("issues", .array(issues.map(\.json))),
        ])
    }

    /// Shows a PNG as an image card (default) or full-screen on the canvas.
    public func image(_ json: JSONValue) throws -> JSONValue {
        let target = json["target"]?.string ?? "card"
        switch target {
        case "canvas":
            guard let png = (json["png"] ?? json["data"])?.string else { throw ControlError(400, "missing png (base64 PNG data)") }
            var commands: [JSONValue] = [["op": "clear", "color": "background"], ["op": "image", "png": .string(png), "fit": .string(json["fit"]?.string ?? "contain")]]
            if let title = json["title"]?.string {
                commands.append(["op": "text", "text": .string(title), "x": 6, "y": 222, "font": "label", "color": "text"])
            }
            var o: [String: JSONValue] = ["commands": .array(commands)]
            o["board"] = json["board"]
            o["focus"] = json["focus"]
            return try draw(.object(o))
        case "card":
            var o = json.object ?? [:]
            o["kind"] = "image"
            if o["body"] == nil { o["body"] = o["caption"] }
            o["caption"] = nil
            o["target"] = nil
            o["fit"] = nil
            if o["title"] == nil { o["title"] = "Image" }
            return try pushCard(.object(o))
        default:
            throw ControlError(400, "target must be card or canvas")
        }
    }

    // MARK: Questions

    /// Puts a question card up. With `wait` (default), blocks until it is
    /// answered, dismissed or times out, and returns the outcome.
    public func ask(_ json: JSONValue) throws -> JSONValue {
        let board = try resolveBoard(json["board"]?.string)
        guard let prompt = (json["prompt"] ?? json["question"] ?? json["title"])?.string, !prompt.isEmpty else {
            throw ControlError(400, "missing prompt")
        }
        var options = (json["options"]?.array ?? []).compactMap { $0.string?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if json["options"] != nil, json["options"]?.array == nil { throw ControlError(400, "options must be an array of strings") }
        if options.isEmpty { options = ["Yes", "No"] }
        guard options.count <= Card.Limits.options else { throw ControlError(400, "at most \(Card.Limits.options) options fit on the screen") }
        let timeout = max(1, min(ControlCenter.maxAskTimeout, json["timeout"]?.double ?? ControlCenter.defaultAskTimeout))
        let expires = Date().addingTimeInterval(timeout)
        let id = json["id"]?.string.map { String($0.prefix(64)) } ?? nextID("ask")

        var card = Card(id: id, kind: .question, title: Card.clip(prompt, Card.Limits.title), tone: .warn, expires: expires)
        var issues: [String] = []
        var fields = json.object ?? [:]
        for key in ["title", "prompt", "question", "options", "value", "values"] { fields[key] = nil }
        card.apply(.object(fields), issues: &issues)
        card.options = options.map { Card.clip($0, Card.Limits.option) }

        let question = Question(id: id, board: board, prompt: prompt, options: card.options, expires: expires)
        lock.lock()
        if let old = questions[id], old.status == "pending" {
            lock.unlock()
            throw ControlError(409, "question \"\(id)\" is already waiting")
        }
        questions[id] = question
        lock.unlock()
        let focus = json["focus"]?.bool == true ? AgentFeedScreen.screenID : nil
        try onBoard(board, focus: focus) { _, s in s.feed.upsert(card) }
        publishPending(board)

        if json["wait"]?.bool == false { return status(question) }
        return wait(for: id, seconds: timeout + 1)
    }

    /// The state of a question, waiting up to `seconds` for it to resolve.
    public func askStatus(_ id: String, wait seconds: Double) throws -> JSONValue {
        lock.lock()
        let known = questions[id] != nil
        lock.unlock()
        guard known else { throw ControlError(404, "no question \"\(id)\"") }
        return wait(for: id, seconds: max(0, min(ControlCenter.maxAskTimeout, seconds)))
    }

    private func wait(for id: String, seconds: Double) -> JSONValue {
        let deadline = Date().addingTimeInterval(seconds)
        lock.lock()
        var overdue = false
        while true {
            guard let q = questions[id] else {
                lock.unlock()
                return ["id": .string(id), "status": "unknown"]
            }
            let now = Date()
            if q.status != "pending" { break }
            if q.expires <= now || stopped { overdue = true; break }
            if deadline <= now { break }
            _ = lock.wait(until: min(deadline, q.expires))
        }
        lock.unlock()
        if overdue { expire(id) }
        lock.lock()
        defer { lock.unlock() }
        guard let q = questions[id] else { return ["id": .string(id), "status": "unknown"] }
        return statusLocked(q)
    }

    private func status(_ q: Question) -> JSONValue {
        lock.lock()
        defer { lock.unlock() }
        return statusLocked(q)
    }

    private func statusLocked(_ q: Question) -> JSONValue {
        .object([
            ("id", .string(q.id)), ("board", .string(q.board)), ("status", .string(q.status)),
            ("answer", q.answer.map { .string(q.options[$0]) }), ("index", q.answer.map { JSONValue($0) }),
            ("options", .array(q.options.map { .string($0) })),
            ("expires", .string(ISO8601DateFormatter().string(from: q.expires))),
        ])
    }

    /// Records the outcome of a question and wakes its waiters.
    func resolve(_ id: String, option: Int?, status: String) {
        lock.lock()
        guard let q = questions[id], q.status == "pending" else {
            lock.unlock()
            return
        }
        q.status = status
        q.answer = option.flatMap { q.options.indices.contains($0) ? $0 : nil }
        q.resolvedAt = Date()
        lock.broadcast()
        let board = q.board
        lock.unlock()
        // Async: this can run inside the hub's deck lock (a tap), and the
        // hub may need its own thread to update the attention marker.
        DispatchQueue.global().async { [weak self] in self?.publishPending(board) }
    }

    /// Answers a pending question as if its option had been tapped. For tests
    /// and for answering from another surface (the Mac app's notification).
    public func answer(_ id: String, option: Int) throws {
        lock.lock()
        let q = questions[id]
        lock.unlock()
        guard let q else { throw ControlError(404, "no question \"\(id)\"") }
        guard q.options.indices.contains(option) else { throw ControlError(400, "option \(option) out of range") }
        _ = try? onBoard(q.board) { _, s in s.feed.remove(id) }
        resolve(id, option: option, status: "answered")
    }

    private func expire(_ id: String) {
        lock.lock()
        let q = questions[id]
        lock.unlock()
        guard let q, q.status == "pending" else { return }
        _ = try? onBoard(q.board) { _, s in s.feed.remove(id) }
        resolve(id, option: nil, status: "timeout")
    }

    func pendingCount(_ board: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return questions.values.filter { $0.board == board && $0.status == "pending" }.count
    }

    private func publishPending(_ board: String) {
        hub.pendingQuestionsChanged(board, count: pendingCount(board))
        hub.requestRedraw(board)
    }

    /// Expires overdue questions and forgets old outcomes.
    func sweep() {
        lock.lock()
        let now = Date()
        let overdue = questions.values.filter { $0.status == "pending" && $0.expires <= now }.map(\.id)
        for (id, q) in questions where q.status != "pending" && (q.resolvedAt ?? now) < now.addingTimeInterval(-600) {
            questions[id] = nil
        }
        lock.unlock()
        for id in overdue { expire(id) }
    }

    // MARK: Pages, touch, screenshots

    public func showPage(board hint: String?, page: String) throws -> JSONValue {
        let board = try resolveBoard(hint)
        let aliases = ["feed": AgentFeedScreen.screenID, "cards": AgentFeedScreen.screenID, "canvas": AgentCanvasScreen.screenID]
        let target = aliases[page.lowercased()] ?? page
        let found: (Bool, [String]) = try onBoard(board) { deck, _ in
            let ids = deck.screens.map(\.id)
            guard let id = ids.first(where: { $0 == target }) ?? deck.screens.first(where: { $0.title.lowercased() == target.lowercased() })?.id else {
                return (false, ids)
            }
            return (deck.show(id, at: hub.time), ids)
        }
        guard found.0 else {
            throw ControlError(404, "no page \"\(page)\"", extra: ["pages": .array(found.1.map { .string($0) })])
        }
        notePageSwitch(board)
        return ["board": .string(board), "page": .string(target)]
    }

    /// Injects a gesture as touch events, exactly as a board would report it.
    public func touch(board hint: String?, _ json: JSONValue) throws -> JSONValue {
        let board = try resolveBoard(hint)
        let gesture = json["gesture"]?.string ?? (json["long"]?.bool == true ? "long" : "tap")
        let x = json["x"]?.int ?? Display.width / 2, y = json["y"]?.int ?? Display.height / 2
        guard (0..<Display.width).contains(x), (0..<Display.height).contains(y) else {
            throw ControlError(400, "x, y must be on the \(Display.width)x\(Display.height) screen")
        }
        let t = hub.time
        let p = Point(x, y)
        var events: [TouchEvent]
        switch gesture {
        case "tap":
            events = [TouchEvent(.down, p, time: t), TouchEvent(.up, p, time: t + 0.08)]
        case "long", "longpress", "long-press":
            events = [TouchEvent(.down, p, time: t), TouchEvent(.move, p, time: t + GestureRecognizer.longPressTime + 0.05), TouchEvent(.up, p, time: t + 0.7)]
        case "swipe":
            let d = 80
            let to: Point
            switch json["direction"]?.string ?? "up" {
            case "up": to = Point(x, y - d)
            case "down": to = Point(x, y + d)
            case "left": to = Point(x - d, y)
            case "right": to = Point(x + d, y)
            default: throw ControlError(400, "direction must be up, down, left or right")
            }
            events = [TouchEvent(.down, p, time: t), TouchEvent(.move, to, time: t + 0.1), TouchEvent(.up, to, time: t + 0.15)]
        default:
            throw ControlError(400, "gesture must be tap, long or swipe")
        }
        let before: String? = hub.withDeck(board) { $0.current?.id } ?? nil
        let after: String? = try onBoard(board) { deck, _ in
            for e in events { deck.handle(e) }
            return deck.current?.id
        }
        if before != after { notePageSwitch(board) }
        return .object([("board", .string(board)), ("gesture", .string(gesture)), ("x", JSONValue(x)), ("y", JSONValue(y)), ("page", after.map { .string($0) })])
    }

    /// The board's current frame, upscaled by `scale` (1...4).
    public func screenshot(board hint: String?, scale: Int = 1) throws -> Bitmap {
        let board = try resolveBoard(hint)
        // Let a page slide finish so the shot shows the page, not the motion.
        lock.lock()
        let since = lastPageSwitch[board].map { Date().timeIntervalSince($0) }
        lock.unlock()
        if let since, since < 0.3 { Thread.sleep(forTimeInterval: 0.3 - since) }
        guard let frame = hub.currentFrame(board) else { throw ControlError(404, "no frame for board \"\(board)\"") }
        let s = max(1, min(4, scale))
        return s == 1 ? frame : frame.scaled(width: frame.width * s, height: frame.height * s)
    }

    // MARK: HTTP routing

    /// Routes one API request. Authentication is the server's job.
    public func handle(_ request: HTTPRequest) -> HTTPResponse {
        do {
            return try route(request)
        } catch let error as ControlError {
            return .error(error.status, error.message, extra: error.extra)
        } catch let error as JSONParseError {
            return .error(400, "\(error)")
        } catch {
            return .error(500, "\(error)")
        }
    }

    private func body(_ request: HTTPRequest) throws -> JSONValue {
        if request.body.isEmpty { return [:] }
        let json = try JSONValue.parse(request.body)
        guard json.object != nil else { throw ControlError(400, "expected a JSON object body") }
        return json
    }

    /// Body with `board` filled from the query string when missing.
    private func bodyWithBoard(_ request: HTTPRequest, board: String? = nil) throws -> JSONValue {
        var o = try body(request).object ?? [:]
        if let b = board ?? request.query["board"], o["board"] == nil { o["board"] = .string(b) }
        return .object(o)
    }

    private func route(_ r: HTTPRequest) throws -> HTTPResponse {
        let s = r.segments
        guard s.first == "v1" else { throw ControlError(404, "unknown path \(r.path); the API lives under /v1") }
        let rest = Array(s.dropFirst())
        switch (r.method, rest.count, rest.first ?? "") {
        case ("GET", 1, "health"):
            return .json(["ok": true, "service": "glance-control", "api": 1])
        case ("GET", 1, "boards"):
            return .json(boardsJSON())
        case ("GET", 3, "boards") where rest[2] == "screenshot":
            let bitmap = try screenshot(board: rest[1], scale: Int(r.query["scale"] ?? "1") ?? 1)
            return HTTPResponse(status: 200, headers: [("Content-Type", "image/png")], body: PNG.encode(bitmap))
        case ("POST", 3, "boards") where rest[2] == "page":
            let b = try body(r)
            guard let page = b["page"]?.string ?? r.query["page"] else { throw ControlError(400, "missing page") }
            return .json(try showPage(board: rest[1], page: page))
        case ("POST", 3, "boards") where rest[2] == "touch" || rest[2] == "tap":
            return .json(try touch(board: rest[1], try body(r)))
        case ("GET", 1, "cards"):
            return .json(try listCards(board: r.query["board"]))
        case ("DELETE", 1, "cards"):
            return .json(try clearCards(board: r.query["board"]))
        case ("POST", 1, "cards"):
            return .json(try pushCard(try bodyWithBoard(r)))
        case ("POST", 1, "notify"):
            return .json(try pushCard(try bodyWithBoard(r), kind: .notification))
        case ("POST", 1, "progress"):
            return .json(try pushCard(try bodyWithBoard(r), kind: .progress))
        case ("POST", 1, "metric"):
            return .json(try pushCard(try bodyWithBoard(r), kind: .metric))
        case ("PATCH", 2, "cards"), ("POST", 2, "cards"), ("PUT", 2, "cards"):
            return .json(try updateCard(rest[1], try bodyWithBoard(r)))
        case ("DELETE", 2, "cards"):
            return .json(try dismissCard(rest[1], board: r.query["board"]))
        case ("POST", 1, "draw"):
            return .json(try draw(try bodyWithBoard(r)))
        case ("POST", 1, "image"):
            if r.headers["content-type"]?.hasPrefix("image/png") == true {
                var o: [String: JSONValue] = ["png": .string(r.body.base64EncodedString())]
                for (k, v) in r.query { o[k] = .string(v) }
                if let f = r.query["focus"] { o["focus"] = .bool(f == "true" || f == "1") }
                return .json(try image(.object(o)))
            }
            return .json(try image(try bodyWithBoard(r)))
        case ("POST", 1, "ask"):
            return .json(try ask(try bodyWithBoard(r)))
        case ("GET", 2, "ask"):
            return .json(try askStatus(rest[1], wait: Double(r.query["wait"] ?? "0") ?? 0))
        case ("POST", 3, "ask") where rest[2] == "answer":
            let b = try body(r)
            guard let i = b["index"]?.int ?? b["option"]?.int else { throw ControlError(400, "missing index") }
            try answer(rest[1], option: i)
            return .json(try askStatus(rest[1], wait: 0))
        default:
            throw ControlError(404, "no route \(r.method) \(r.path)")
        }
    }
}

extension ControlCenter.BoardScreens {
    func feedCount(_ hub: ControlHub, _ board: String) -> Int {
        hub.withDeck(board) { _ in feed.cards.count } ?? 0
    }
}
