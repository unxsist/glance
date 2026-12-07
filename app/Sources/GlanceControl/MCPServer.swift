import Foundation

/// A Model Context Protocol server over stdio that exposes the control API as
/// tools. JSON-RPC is implemented directly: one message per line.
///
/// It speaks both eras of the protocol: the stateless 2026-07-28 revision
/// (`server/discover`, per-request `_meta`) and the `initialize` handshake of
/// 2025-11-25 and earlier, which most clients still use.
public final class MCPServer {
    public static let modernVersion = "2026-07-28"
    public static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static var supportedVersions: [String] { [modernVersion] + legacyVersions }
    static let versionKey = "io.modelcontextprotocol/protocolVersion"
    static let capabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    static let serverInfoKey = "io.modelcontextprotocol/serverInfo"

    public let client: ControlClient
    private let output: (String) -> Void
    private let log: (String) -> Void
    private let lock = NSLock()
    private let inFlight = DispatchGroup()
    private var cancelled: Set<String> = []
    /// Ask ids by request id, so a cancelled ask takes its card down.
    private var asks: [String: String] = [:]
    private var legacyVersion: String?

    /// - Parameters:
    ///   - output: receives each outgoing message (one line, no newline).
    ///   - log: diagnostics; stdout is reserved for protocol messages.
    public init(client: ControlClient, output: @escaping (String) -> Void, log: @escaping (String) -> Void = { _ in }) {
        self.client = client
        self.output = output
        self.log = log
    }

    static let serverInfo: JSONValue = [
        "name": "glance", "title": "Glance desk screens", "version": "0.1.0",
        "description": "Show notifications, progress, drawings and images on the user's 320x240 desk touchscreens, and ask questions answered by tap.",
    ]

    static let instructions = """
        Glance is one or more small 320x240 touchscreens on the user's desk, beside the keyboard. The user glances at them \
        while working; they are not reading your chat. Use them for things worth a glance: a notification when a long task \
        finishes or fails, live progress of a long build/test/deploy, a question with up to 4 short answers when you need a \
        decision and can wait for it, or a small picture (diagram, status poster, chart, pixel art). Keep text short (titles \
        under ~30 characters, bodies under ~120); it is a 2.4 inch screen. Do not spam: update one progress card by id \
        instead of pushing many notices. The screens use a dark neon HUD look; prefer theme colour names (accent, accent2, ok, \
        warn, danger, text, dim) over hex.
        """

    // MARK: Input

    /// Reads stdin until EOF, then waits for running tool calls to finish.
    public func run() {
        while let line = readLine(strippingNewline: true) {
            handle(line: line)
        }
        inFlight.wait()
    }

    /// Handles one incoming line. Tool calls run on a background thread;
    /// everything else answers immediately.
    public func handle(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let message: JSONValue
        do {
            message = try JSONValue.parse(trimmed)
        } catch {
            send(error: nil, code: -32700, message: "Parse error: \(error)")
            return
        }
        if message.array != nil {
            send(error: nil, code: -32600, message: "Batches are not supported")
            return
        }
        guard message.object != nil, message["jsonrpc"]?.string == "2.0", let method = message["method"]?.string else {
            // A response to something we never sent, or junk: ignore responses, flag junk.
            if message["result"] == nil, message["error"] == nil {
                send(error: message["id"], code: -32600, message: "Invalid request")
            }
            return
        }
        let params = message["params"] ?? [:]
        guard let id = message["id"], !id.isNull else {
            notification(method, params)
            return
        }
        request(id: id, method: method, params: params)
    }

    /// Waits for background tool calls (for tests).
    public func waitForIdle() { inFlight.wait() }

    private func notification(_ method: String, _ params: JSONValue) {
        switch method {
        case "notifications/cancelled":
            guard let rid = params["requestId"].map(MCPServer.key) else { return }
            lock.lock()
            cancelled.insert(rid)
            let ask = asks[rid]
            lock.unlock()
            if let ask { _ = try? client.call("DELETE", "/v1/cards/\(ControlClient.escape(ask))") }
        default:
            break  // initialized, progress, roots/list_changed, ...: nothing to do.
        }
    }

    static func key(_ id: JSONValue) -> String { id.serialized() }

    private func request(id: JSONValue, method: String, params: JSONValue) {
        // Modern (2026-07-28) requests carry the version in _meta.
        let meta = params["_meta"]
        let requested = meta?[MCPServer.versionKey]?.string
        let modern = requested != nil
        if let requested, !MCPServer.supportedVersions.contains(requested) {
            send(error: id, code: -32022, message: "Unsupported protocol version",
                 data: ["supported": .array(MCPServer.supportedVersions.map { .string($0) }), "requested": .string(requested)])
            return
        }
        if modern, meta?[MCPServer.capabilitiesKey] == nil {
            send(error: id, code: -32602, message: "Missing \(MCPServer.capabilitiesKey) in _meta")
            return
        }

        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string ?? MCPServer.legacyVersions[0]
            let version = MCPServer.legacyVersions.contains(asked) ? asked : MCPServer.legacyVersions[0]
            lock.lock()
            legacyVersion = version
            lock.unlock()
            send(result: id, [
                "protocolVersion": .string(version),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": MCPServer.serverInfo,
                "instructions": .string(MCPServer.instructions),
            ], modern: false)
        case "server/discover":
            send(result: id, [
                "supportedVersions": .array(MCPServer.supportedVersions.map { .string($0) }),
                "capabilities": ["tools": [:]],
                "instructions": .string(MCPServer.instructions),
                "ttlMs": 3_600_000, "cacheScope": "public",
            ], modern: true)
        case "ping":
            send(result: id, [:], modern: modern)
        case "tools/list":
            var result: [String: JSONValue] = ["tools": .array(MCPTools.all.map(\.json))]
            if modern {
                result["ttlMs"] = 3_600_000
                result["cacheScope"] = "public"
            }
            send(result: id, .object(result), modern: modern)
        case "tools/call":
            guard let name = params["name"]?.string, let tool = MCPTools.all.first(where: { $0.name == name }) else {
                send(error: id, code: -32602, message: "Unknown tool: \(params["name"]?.string ?? "(none)")")
                return
            }
            let arguments = params["arguments"] ?? [:]
            guard arguments.object != nil else {
                send(error: id, code: -32602, message: "arguments must be an object")
                return
            }
            let rid = MCPServer.key(id)
            inFlight.enter()
            let thread = Thread { [self] in
                defer { inFlight.leave() }
                let result = MCPTools.call(tool, arguments, client: client) { askID in
                    self.lock.lock()
                    self.asks[rid] = askID
                    self.lock.unlock()
                }
                lock.lock()
                let skip = cancelled.remove(rid) != nil
                asks[rid] = nil
                lock.unlock()
                if !skip { send(result: id, result, modern: modern) }
            }
            thread.start()
        case "logging/setLevel":
            send(result: id, [:], modern: modern)
        default:
            send(error: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: Output

    private func send(result id: JSONValue, _ result: JSONValue, modern: Bool) {
        var r = result.object ?? [:]
        if modern {
            r["resultType"] = "complete"
            var meta = r["_meta"]?.object ?? [:]
            meta[MCPServer.serverInfoKey] = ["name": "glance", "version": "0.1.0"]
            r["_meta"] = .object(meta)
        }
        write(["jsonrpc": "2.0", "id": id, "result": .object(r)])
    }

    private func send(error id: JSONValue?, code: Int, message: String, data: JSONValue? = nil) {
        var e: [String: JSONValue] = ["code": JSONValue(code), "message": .string(message)]
        if let data { e["data"] = data }
        write(["jsonrpc": "2.0", "id": id ?? .null, "error": .object(e)])
    }

    private func write(_ message: JSONValue) {
        // serialized() escapes newlines, so each message is exactly one line.
        let line = message.serialized()
        lock.lock()
        output(line)
        lock.unlock()
    }
}

/// The tools the MCP server offers and how each maps onto the HTTP API.
enum MCPTools {
    struct Tool {
        var name: String
        var title: String
        var description: String
        var schema: JSONValue
        var readOnly = false
        var json: JSONValue {
            [
                "name": .string(name), "title": .string(title), "description": .string(description), "inputSchema": schema,
                "annotations": ["title": .string(title), "readOnlyHint": .bool(readOnly), "destructiveHint": false, "openWorldHint": false],
            ]
        }
    }

    static let boardProperty: JSONValue = ["type": "string", "description": "Board id or name from glance_boards. Omit for the first board."]
    static let toneProperty: JSONValue = [
        "type": "string", "enum": ["accent", "accent2", "ok", "warn", "danger", "dim"],
        "description": "Colour: accent (cyan, info), accent2 (magenta), ok (green, success), warn (amber, needs attention), danger (red, failure), dim.",
    ]
    static let sourceProperty: JSONValue = ["type": "string", "description": "Short sender label shown on the card, e.g. your agent name and project: \"claude · api\"."]

    static func object(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var o: [String: JSONValue] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        if !required.isEmpty { o["required"] = .array(required.map { .string($0) }) }
        return .object(o)
    }

    static let opNames: [JSONValue] = ["clear", "background", "header", "rect", "gradient", "line", "polyline", "polygon", "circle", "ring",
                                       "text", "paragraph", "panel", "button", "bar", "sparkline", "gauge", "badge", "dot", "stat", "image", "pixels", "scanlines"]

    static let all: [Tool] = [
        Tool(
            name: "glance_notify", title: "Show a notification",
            description: """
                Push a notification card to the user's desk screen (320x240 touchscreen beside the keyboard). Use it when \
                something finished, failed, or needs a look, not for chatter. Title under ~30 characters; body under ~120. \
                The card stacks with others; the user swipes through and taps to dismiss. Reuse an id to replace a card.
                """,
            schema: object([
                "title": ["type": "string", "description": "Headline, short."],
                "body": ["type": "string", "description": "One or two short sentences."],
                "tone": toneProperty, "source": sourceProperty,
                "icon": ["type": "string", "description": "Optional icon name; unknown names show the initial letter."],
                "id": ["type": "string", "description": "Card id to replace an earlier card."],
                "focus": ["type": "boolean", "description": "Switch the board to the card page. Default false: only do this for important events."],
                "board": boardProperty,
            ], required: ["title"])),
        Tool(
            name: "glance_progress", title: "Show or update progress",
            description: """
                Show live progress of a long task (build, test run, deploy, migration) as a card with a big percentage and \
                bar. Call once with an id, then call again with the same id to update value/detail; finish with value 1 \
                (shows DONE) or a danger tone on failure. value is 0..1; omit it or pass null for an indeterminate sweep. \
                Update at most every few seconds.
                """,
            schema: object([
                "id": ["type": "string", "description": "Stable id for this task, e.g. \"build-api\". Required to update later."],
                "title": ["type": "string"], "value": ["type": ["number", "null"], "minimum": 0, "maximum": 1],
                "detail": ["type": "string", "description": "Line under the bar, e.g. \"step 3 of 7: linking\"."],
                "tone": toneProperty, "source": sourceProperty, "board": boardProperty,
                "remove": ["type": "boolean", "description": "Take the card down instead of updating it."],
            ], required: ["id"])),
        Tool(
            name: "glance_metric", title: "Show a metric chart",
            description: """
                Show a number with a small chart: title, the latest value large with its unit, and a line (or bars) of \
                recent values. Good for coverage, latency, cost, queue depth. Reuse the id to update; pass append to add samples.
                """,
            schema: object([
                "id": ["type": "string"], "title": ["type": "string"],
                "values": ["type": "array", "items": ["type": "number"], "description": "Samples oldest first; the last is shown large."],
                "append": ["type": "array", "items": ["type": "number"], "description": "Samples to add to an existing metric card."],
                "unit": ["type": "string", "description": "e.g. \"ms\", \"%\", \"$\"."],
                "chart": ["type": "string", "enum": ["line", "bars"]],
                "tone": toneProperty, "source": sourceProperty, "board": boardProperty,
            ], required: ["title"])),
        Tool(
            name: "glance_ask", title: "Ask the user a question",
            description: """
                Ask the user a multiple-choice question on the desk screen and wait for the tapped answer. Up to 4 short \
                options (1-3 words each; each becomes a big button). Blocks until answered, dismissed or timed out; the \
                result says which. Use it when you need a decision and can wait; it is quicker for the user than typing. \
                Put context in detail, not in the prompt. Default timeout 120 s.
                """,
            schema: object([
                "prompt": ["type": "string", "description": "The question, under ~60 characters."],
                "options": ["type": "array", "items": ["type": "string"], "maxItems": 4, "minItems": 1, "description": "Default [\"Yes\", \"No\"]."],
                "detail": ["type": "string", "description": "One short line of context under the question."],
                "timeout": ["type": "number", "minimum": 5, "maximum": 3600, "description": "Seconds to wait (default 120)."],
                "focus": ["type": "boolean", "description": "Switch the board to the question. Default true."],
                "source": sourceProperty, "board": boardProperty,
            ], required: ["prompt"])),
        Tool(
            name: "glance_draw", title: "Draw on the screen",
            description: """
                Draw a picture on the board's canvas page: a diagram, status poster, dashboard, chart or pixel art. The \
                screen is 320x240 pixels, origin top-left, dark HUD background already painted. commands run in order. \
                Each is an object with op and fields:
                clear{color} background{} header{title,trailing} rect{x,y,w,h,color,fill=true,width,radius,chamfer} \
                gradient{x,y,w,h,from,to,horizontal} line{from:[x,y],to:[x,y],color,width} polyline{points:[[x,y]...],color,width,closed} \
                polygon{points,color,fill} circle{center:[x,y],r,color,fill,width} ring{center,r,thickness,start,end (degrees clockwise from 12)} \
                text{text,x,y,font,color,align(left|center|right),maxWidth} paragraph{text,x,y,w,h,font,color,align} \
                panel{x,y,w,h,title,tone,highlighted} button{x,y,w,h,label,tone} bar{x,y,w,h,value 0..1,tone,segments} \
                sparkline{x,y,w,h,values,tone} gauge{center,r,value 0..1,tone,label} badge{x,y,text,tone} dot{x,y,tone} \
                stat{x,y,label,value,tone} image{png base64,x,y,w,h,fit(contain|cover|stretch|none)} \
                pixels{x,y,scale,rows:["..##.."],palette:{"#":"accent"}} scanlines{opacity}.
                Colours: theme roles background, panel, edge, text, dim, accent, accent2, ok, warn, danger (follow the \
                user's theme) or #rrggbb / #rrggbbaa; add @0.5 for alpha ("accent@0.3"). Fonts: tiny (5x8 px), small \
                (6x12), body (8x16), large (12x24), label (14 px), labelBold, heading (18 px bold), title, titleLarge, \
                display (24), displayLarge (36), numeral (56, digits only). y is the top of the text. Text under 10 px tall is \
                hard to read. The result lists any problems per command; fix them and redraw.
                """,
            schema: object([
                "commands": ["type": "array", "maxItems": 1000, "items": [
                    "type": "object", "required": ["op"], "properties": ["op": ["type": "string", "enum": .array(opNames)]],
                ]],
                "focus": ["type": "boolean", "description": "Switch the board to the canvas page (default true)."],
                "board": boardProperty,
            ], required: ["commands"])),
        Tool(
            name: "glance_image", title: "Show an image",
            description: """
                Show a PNG on the desk screen, either as a card (default, with a caption) or full screen on the canvas \
                page. Pass a file path on this machine or base64 PNG data. Large images are scaled to fit 320x240; \
                8-bit grey, RGB, RGBA and palette PNGs, not interlaced.
                """,
            schema: object([
                "path": ["type": "string", "description": "Path to a PNG file on the machine running this MCP server."],
                "png": ["type": "string", "description": "Base64 PNG data (instead of path)."],
                "title": ["type": "string"], "caption": ["type": "string"],
                "target": ["type": "string", "enum": ["card", "canvas"]],
                "fit": ["type": "string", "enum": ["contain", "cover", "stretch", "none"], "description": "For target canvas."],
                "source": sourceProperty, "board": boardProperty,
            ])),
        Tool(
            name: "glance_screenshot", title: "Look at the screen",
            description: "Return a PNG of what a board shows right now (320x240, optionally scaled up). Use it to check a drawing you made.",
            schema: object([
                "board": boardProperty,
                "scale": ["type": "integer", "minimum": 1, "maximum": 4, "description": "Upscale factor (default 2)."],
            ]), readOnly: true),
        Tool(
            name: "glance_boards", title: "List desk screens",
            description: "List the connected desk screens with their ids, pages, card counts and pending questions.",
            schema: object([:]), readOnly: true),
        Tool(
            name: "glance_page", title: "Switch page",
            description: "Switch a board to a page: \"feed\" (agent cards), \"canvas\" (drawings), or any page id from glance_boards. Only when the user would want it.",
            schema: object(["page": ["type": "string"], "board": boardProperty], required: ["page"])),
        Tool(
            name: "glance_dismiss", title: "Remove a card",
            description: "Take a card down by id (a notification, progress or metric you pushed earlier).",
            schema: object(["id": ["type": "string"], "board": boardProperty], required: ["id"])),
    ]

    static func text(_ s: String, structured: JSONValue? = nil, isError: Bool = false) -> JSONValue {
        var o: [String: JSONValue] = ["content": [["type": "text", "text": .string(s)]], "isError": .bool(isError)]
        if let structured { o["structuredContent"] = structured }
        return .object(o)
    }

    /// Runs a tool. Failures come back as `isError` results so the model can
    /// read them and correct itself.
    static func call(_ tool: Tool, _ args: JSONValue, client: ControlClient, onAsk: (String) -> Void) -> JSONValue {
        var a = args.object ?? [:]
        do {
            switch tool.name {
            case "glance_notify":
                let r = try client.call("POST", "/v1/notify", .object(a))
                return text("Shown on \(r["board"]?.string ?? "board") as card \(r["card"]?["id"]?.string ?? "?").\(issues(r))", structured: r)
            case "glance_progress":
                guard let id = a["id"]?.string else { return text("id is required", isError: true) }
                if a["remove"]?.bool == true {
                    let r = try client.call("DELETE", "/v1/cards/\(ControlClient.escape(id))")
                    return text("Removed \(id).", structured: r)
                }
                a["remove"] = nil
                if a["title"] == nil {
                    // Updating: keep the existing title.
                    if (try? client.call("GET", "/v1/cards")["cards"]?.array?.contains { $0["id"]?.string == id }) != true { a["title"] = .string(id) }
                }
                let r = try client.call("POST", "/v1/progress", .object(a))
                let v = r["card"]?["value"]?.double
                return text("Progress \(id): \(v.map { "\(Int($0 * 100))%" } ?? "working").\(issues(r))", structured: r)
            case "glance_metric":
                let r = try client.call("POST", "/v1/metric", .object(a))
                return text("Metric shown as card \(r["card"]?["id"]?.string ?? "?").\(issues(r))", structured: r)
            case "glance_ask":
                let id = "ask-mcp-\(UInt32.random(in: 0...UInt32.max))"
                a["id"] = .string(id)
                if a["focus"] == nil { a["focus"] = true }
                if let detail = a["detail"] { a["body"] = detail; a["detail"] = nil }
                onAsk(id)
                let timeout = a["timeout"]?.double ?? ControlCenter.defaultAskTimeout
                let r = try client.call("POST", "/v1/ask", .object(a), timeout: timeout + 30)
                switch r["status"]?.string {
                case "answered": return text("The user answered: \(r["answer"]?.string ?? "?")", structured: r)
                case "dismissed": return text("The user dismissed the question without answering.", structured: r)
                default: return text("No answer within \(Int(timeout)) seconds (timed out). The user may be away.", structured: r)
                }
            case "glance_draw":
                if a["focus"] == nil { a["focus"] = true }
                let r = try client.call("POST", "/v1/draw", .object(a))
                let list = r["issues"]?.array ?? []
                let note = list.isEmpty ? "No problems." : "Problems:\n" + list.map { i in
                    "- " + (i["index"]?.int.map { "#\($0) " } ?? "") + (i["op"]?.string.map { "\($0): " } ?? "") + (i["message"]?.string ?? "")
                }.joined(separator: "\n")
                return text("Drew \(r["drawn"]?.int ?? 0) commands on \(r["board"]?.string ?? "board"). \(note) Use glance_screenshot to check it.", structured: r)
            case "glance_image":
                if let path = a["path"]?.string {
                    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                    guard let data = try? Data(contentsOf: url) else { return text("Cannot read \(path)", isError: true) }
                    a["png"] = .string(data.base64EncodedString())
                    a["path"] = nil
                    if a["title"] == nil { a["title"] = .string(url.lastPathComponent) }
                }
                guard a["png"] != nil else { return text("Pass path or png.", isError: true) }
                let r = try client.call("POST", "/v1/image", .object(a))
                return text("Image shown on \(r["board"]?.string ?? "board").\(issues(r))", structured: r)
            case "glance_screenshot":
                let scale = a["scale"]?.int ?? 2
                let png = try client.screenshot(board: a["board"]?.string, scale: scale)
                return [
                    "content": [
                        ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"],
                        ["type": "text", "text": .string("Board screen, 320x240 shown at \(scale)x.")],
                    ],
                    "isError": false,
                ]
            case "glance_boards":
                let r = try client.call("GET", "/v1/boards")
                let lines = (r["boards"]?.array ?? []).map { b in
                    "\(b["id"]?.string ?? "?") (\(b["name"]?.string ?? "")): page \(b["page"]?.string ?? "-"), \(b["cards"]?.int ?? 0) cards, \(b["pendingQuestions"]?.int ?? 0) questions waiting"
                }
                return text(lines.isEmpty ? "No boards." : lines.joined(separator: "\n"), structured: r)
            case "glance_page":
                let board = a["board"]?.string ?? "default"
                let r = try client.call("POST", "/v1/boards/\(ControlClient.escape(board))/page", ["page": a["page"] ?? ""])
                return text("Switched to \(r["page"]?.string ?? "?").", structured: r)
            case "glance_dismiss":
                guard let id = a["id"]?.string else { return text("id is required", isError: true) }
                var path = "/v1/cards/\(ControlClient.escape(id))"
                if let b = a["board"]?.string { path += "?board=\(ControlClient.escape(b))" }
                let r = try client.call("DELETE", path)
                return text("Removed \(id).", structured: r)
            default:
                return text("Unknown tool \(tool.name)", isError: true)
            }
        } catch let error as ControlError {
            var message = error.message
            if let i = error.extra["issues"]?.array, !i.isEmpty { message += ": " + i.compactMap { $0["message"]?.string }.joined(separator: "; ") }
            if let b = error.extra["boards"]?.array { message += " (boards: \(b.compactMap(\.string).joined(separator: ", ")))" }
            if let p = error.extra["pages"]?.array { message += " (pages: \(p.compactMap(\.string).joined(separator: ", ")))" }
            return text("Glance: \(message)", isError: true)
        } catch {
            return text("Glance: \(error)", isError: true)
        }
    }

    static func issues(_ r: JSONValue) -> String {
        guard let list = r["issues"]?.array, !list.isEmpty else { return "" }
        return " Notes: " + list.compactMap(\.string).joined(separator: "; ")
    }
}
