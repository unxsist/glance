import Foundation
import GlanceControl
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// glancectl: drive Glance desk screens from scripts and agents.
// Run `glancectl help` for usage.

let usage = """
    glancectl: put things on Glance desk screens and ask questions on them.

    usage: glancectl [--host HOST[:PORT]] [--token TOKEN] [--board BOARD] <command> ...

      boards                               list boards, their pages and waiting questions
      notify TITLE [BODY] [--tone T] [--source S] [--icon NAME] [--id ID] [--focus]
      progress ID [VALUE] [--title T] [--detail D] [--tone T] [--indeterminate] [--done] [--remove]
                                           VALUE is 0..1 or a percentage like 42%
      metric TITLE VALUES [--unit U] [--chart line|bars] [--id ID] [--append]
                                           VALUES is comma-separated, e.g. 12,15,11,18
      ask PROMPT [OPTION ...] [--detail D] [--timeout SECONDS] [--no-focus] [--json]
                                           prints the tapped option; exit 2 on timeout, 3 if dismissed
      draw [FILE|-] [--no-focus]           draw commands (JSON) from a file or stdin
      image FILE [--title T] [--caption C] [--canvas] [--fit contain|cover|stretch|none]
      screenshot [--out FILE] [--scale N]  save what the board shows as PNG
    \(playUsage)
    \(wallUsage)
    \(makeUsage)
      page PAGE                            switch page: feed, canvas or a page id
      tap X Y [--long]                     inject a touch, as if the board was tapped
      swipe up|down|left|right             inject a swipe
      dismiss ID | clear                   remove one card | all cards
      panel-clock MHZ|default              experiment: the panel's SPI clock, 10..80 MHz (docs/serial.md);
                                           the board keeps it; `default` (40) undoes it, garbled picture or not
      serve --sim [--boards N] [--port P] [--lan] [--demo] [--config PATH] [--token T]
                                           run the control API on virtual boards (no engine needed)
      mcp                                  Model Context Protocol server on stdio, for agents
      gallery [--out DIR] [--scale N]      render the agent screens with sample data to PNG
      hooks | hook | agent ...             Claude Code, Codex and other agents in the cockpit: `glancectl hooks help`
      statusline install | remove | status Claude Code's plan limits for the limits page: `glancectl statusline help`
    \(wifiUsage)
    \(printerUsage)
    \(overheadUsage)
    \(homeUsage)

    Connection: --host/--token, else $GLANCE_HOST/$GLANCE_TOKEN, else ~/.config/glance/control.json
    (%LOCALAPPDATA%\\Glance\\control.json on Windows), written by the running engine: glanced, the Glance
    apps or `glancectl serve`. Override that path with $GLANCE_CONTROL_CONFIG.
    """

var args = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("glancectl: " + message + "\n").utf8))
    exit(code)
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard i + 1 < args.count else { fail("\(name) needs a value") }
    let value = args[i + 1]
    args.removeSubrange(i...i + 1)
    return value
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func positional(_ what: String) -> String {
    guard let i = args.firstIndex(where: { !$0.hasPrefix("--") || $0 == "-" }) else { fail("missing \(what)\n\n\(usage)") }
    return args.remove(at: i)
}

func optionalPositional() -> String? {
    guard let i = args.firstIndex(where: { !$0.hasPrefix("--") || $0 == "-" }) else { return nil }
    return args.remove(at: i)
}

func finishArgs() {
    if let unknown = args.first { fail("unknown argument \(unknown)") }
}

let hostOption = option("--host")
let tokenOption = option("--token")
let boardOption = option("--board")
let command = args.isEmpty ? "help" : args.removeFirst()

func client() -> ControlClient {
    do {
        return try ControlClient.resolve(host: hostOption, token: tokenOption)
    } catch {
        fail("\(error)")
    }
}

func call(_ method: String, _ path: String, _ body: JSONValue? = nil, timeout: Double? = nil) -> JSONValue {
    do {
        return try client().call(method, path, body, timeout: timeout)
    } catch let error as ControlError {
        var message = error.message
        if !error.extra.isEmpty { message += " " + JSONValue.object(error.extra).serialized() }
        fail(message, code: error.status == 503 ? 4 : 1)
    } catch {
        fail("\(error)")
    }
}

func withBoard(_ fields: [(String, JSONValue?)]) -> JSONValue {
    .object(fields + [("board", boardOption.map { .string($0) })])
}

func printIssues(_ r: JSONValue) {
    for issue in r["issues"]?.array ?? [] {
        let text = issue.string ?? [issue["index"]?.int.map { "#\($0)" }, issue["op"]?.string, issue["message"]?.string].compactMap { $0 }.joined(separator: " ")
        FileHandle.standardError.write(Data(("note: " + text + "\n").utf8))
    }
}

func parseValue(_ text: String) -> Double? {
    if text.hasSuffix("%") { return Double(text.dropLast()).map { $0 / 100 } }
    return Double(text).map { $0 > 1 ? $0 / 100 : $0 }
}

func readInput(_ path: String?) -> Data {
    if path == nil || path == "-" { return FileHandle.standardInput.readDataToEndOfFile() }
    guard let data = FileManager.default.contents(atPath: path!) else { fail("cannot read \(path!)") }
    return data
}

switch command {
case "help", "--help", "-h":
    print(usage)

case "boards":
    finishArgs()
    let r = call("GET", "/v1/boards")
    for b in r["boards"]?.array ?? [] {
        let pages = (b["pages"]?.array ?? []).compactMap { $0["id"]?.string }.joined(separator: ", ")
        print("\(b["id"]?.string ?? "?")\t\(b["name"]?.string ?? "")\t\(b["connected"]?.bool == true ? "connected" : "offline")\tpage \(b["page"]?.string ?? "-")\t\(b["cards"]?.int ?? 0) cards\t\(b["pendingQuestions"]?.int ?? 0) waiting\t[\(pages)]")
    }

case "notify":
    let title = positional("TITLE")
    let body = optionalPositional()
    let tone = option("--tone"), source = option("--source"), icon = option("--icon"), id = option("--id")
    let focus = flag("--focus")
    finishArgs()
    let r = call("POST", "/v1/notify", withBoard([
        ("title", .string(title)), ("body", body.map { .string($0) }), ("tone", tone.map { .string($0) }),
        ("source", source.map { .string($0) }), ("icon", icon.map { .string($0) }), ("id", id.map { .string($0) }), ("focus", focus ? true : nil),
    ]))
    printIssues(r)
    print(r["card"]?["id"]?.string ?? "")

case "progress":
    let id = positional("ID")
    let valueText = optionalPositional()
    let title = option("--title"), detail = option("--detail"), tone = option("--tone"), source = option("--source")
    let indeterminate = flag("--indeterminate"), done = flag("--done"), remove = flag("--remove"), focus = flag("--focus")
    finishArgs()
    if remove {
        _ = call("DELETE", "/v1/cards/\(ControlClient.escape(id))" + (boardOption.map { "?board=\(ControlClient.escape($0))" } ?? ""))
        print(id)
        exit(0)
    }
    var value: JSONValue? = nil
    if let valueText {
        guard let v = parseValue(valueText) else { fail("VALUE must be 0..1 or a percentage") }
        value = .number(v)
    }
    if done { value = 1 }
    if indeterminate { value = .null }
    // A new progress card needs a title; default it to the id.
    let existing = (call("GET", "/v1/cards" + (boardOption.map { "?board=\(ControlClient.escape($0))" } ?? ""))["cards"]?.array ?? []).contains { $0["id"]?.string == id }
    let r = call("POST", "/v1/progress", withBoard([
        ("id", .string(id)), ("title", title.map { .string($0) } ?? (existing ? nil : .string(id))), ("value", value),
        ("detail", detail.map { .string($0) }), ("tone", tone.map { .string($0) }), ("source", source.map { .string($0) }), ("focus", focus ? true : nil),
    ]))
    printIssues(r)
    print(id)

case "metric":
    let title = positional("TITLE")
    let valuesText = positional("VALUES")
    let unit = option("--unit"), chart = option("--chart"), id = option("--id"), tone = option("--tone"), source = option("--source")
    let append = flag("--append")
    finishArgs()
    let values = valuesText.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    let r = call("POST", "/v1/metric", withBoard([
        ("title", .string(title)), (append ? "append" : "values", .array(values.map { .number($0) })),
        ("unit", unit.map { .string($0) }), ("chart", chart.map { .string($0) }), ("id", id.map { .string($0) }),
        ("tone", tone.map { .string($0) }), ("source", source.map { .string($0) }),
    ]))
    printIssues(r)
    print(r["card"]?["id"]?.string ?? "")

case "ask":
    let prompt = positional("PROMPT")
    let detail = option("--detail"), source = option("--source")
    let timeout = Double(option("--timeout") ?? "") ?? 120
    let noFocus = flag("--no-focus"), asJSON = flag("--json")
    var options: [String] = []
    while let o = optionalPositional() { options.append(o) }
    finishArgs()
    let r = call("POST", "/v1/ask", withBoard([
        ("prompt", .string(prompt)), ("options", options.isEmpty ? nil : .array(options.map { .string($0) })),
        ("body", detail.map { .string($0) }), ("timeout", .number(timeout)), ("focus", .bool(!noFocus)), ("source", source.map { .string($0) }),
    ]), timeout: timeout + 30)
    if asJSON { print(r.serialized()) }
    switch r["status"]?.string {
    case "answered":
        if !asJSON { print(r["answer"]?.string ?? "") }
        exit(0)
    case "dismissed":
        if !asJSON { FileHandle.standardError.write(Data("glancectl: dismissed without an answer\n".utf8)) }
        exit(3)
    default:
        if !asJSON { FileHandle.standardError.write(Data("glancectl: no answer within \(Int(timeout)) s\n".utf8)) }
        exit(2)
    }

case "draw":
    let path = optionalPositional()
    let noFocus = flag("--no-focus")
    finishArgs()
    let json: JSONValue
    do {
        json = try JSONValue.parse(readInput(path))
    } catch {
        fail("\(error)")
    }
    var body = json.object ?? ["commands": json]
    if let b = boardOption { body["board"] = .string(b) }
    if noFocus { body["focus"] = false }
    let r = call("POST", "/v1/draw", .object(body))
    printIssues(r)
    print("drew \(r["drawn"]?.int ?? 0) commands on \(r["board"]?.string ?? "?")")

case "image":
    let path = positional("FILE")
    let title = option("--title"), caption = option("--caption"), fit = option("--fit")
    let canvas = flag("--canvas"), focus = flag("--focus"), noFocus = flag("--no-focus")
    finishArgs()
    let data = readInput(path)
    let r = call("POST", "/v1/image", withBoard([
        ("png", .string(data.base64EncodedString())), ("title", .string(title ?? URL(fileURLWithPath: path).lastPathComponent)),
        ("caption", caption.map { .string($0) }), ("target", .string(canvas ? "canvas" : "card")), ("fit", fit.map { .string($0) }),
        ("focus", canvas ? .bool(!noFocus) : (focus ? true : nil)),
    ]))
    printIssues(r)
    print(r["card"]?["id"]?.string ?? r["board"]?.string ?? "")

case "screenshot":
    let scale = Int(option("--scale") ?? "1") ?? 1
    let out = option("--out") ?? "glance-\(boardOption ?? "board").png"
    finishArgs()
    do {
        let png = try client().screenshot(board: boardOption, scale: scale)
        try png.write(to: URL(fileURLWithPath: out))
        print(out)
    } catch {
        fail("\(error)")
    }

case "play": playVideo()
case "wall": wallCommand()

case "make": makeCommand()

case "page":
    let page = positional("PAGE")
    finishArgs()
    let r = call("POST", "/v1/boards/\(ControlClient.escape(boardOption ?? "default"))/page", ["page": .string(page)])
    print(r["page"]?.string ?? "")

case "tap":
    let x = Int(positional("X")) ?? -1, y = Int(positional("Y")) ?? -1
    let long = flag("--long")
    finishArgs()
    let r = call("POST", "/v1/boards/\(ControlClient.escape(boardOption ?? "default"))/touch",
                 ["gesture": .string(long ? "long" : "tap"), "x": JSONValue(x), "y": JSONValue(y)])
    print("\(r["gesture"]?.string ?? "") at \(x),\(y); page \(r["page"]?.string ?? "-")")

case "swipe":
    let direction = positional("DIRECTION")
    finishArgs()
    let r = call("POST", "/v1/boards/\(ControlClient.escape(boardOption ?? "default"))/touch",
                 ["gesture": "swipe", "direction": .string(direction), "x": 160, "y": 120])
    print("swipe \(direction); page \(r["page"]?.string ?? "-")")

case "panel-clock":
    let value = positional("MHZ")
    finishArgs()
    var mhz: JSONValue = .null
    if value != "default" {
        guard let n = Int(value), (10...80).contains(n) else { fail("panel-clock takes 10..80 (MHz) or default") }
        mhz = JSONValue(n)
    }
    let r = call("POST", "/v1/boards/\(ControlClient.escape(boardOption ?? "default"))/panel-clock", ["mhz": mhz])
    print("panel clock of \(r["board"]?.string ?? "-"): \(r["mhz"]?.int.map { "\($0) MHz" } ?? "default (40 MHz)")")

case "dismiss":
    let id = positional("ID")
    finishArgs()
    _ = call("DELETE", "/v1/cards/\(ControlClient.escape(id))" + (boardOption.map { "?board=\(ControlClient.escape($0))" } ?? ""))
    print(id)

case "clear":
    finishArgs()
    _ = call("DELETE", "/v1/cards" + (boardOption.map { "?board=\(ControlClient.escape($0))" } ?? ""))

case "serve":
    let sim = flag("--sim")
    let boards = Int(option("--boards") ?? "1") ?? 1
    let port = UInt16(option("--port") ?? "") ?? ControlConfig.defaultPort
    let lan = flag("--lan")
    let demo = flag("--demo")
    let quiet = flag("--quiet")
    let configPath = option("--config")
    let token = option("--token") ?? tokenOption
    finishArgs()
    guard sim else { fail("only --sim is available here; on a Mac the Glance app runs the control server") }
    if Assets.shared.root == nil { fail("assets folder not found; set GLANCE_ASSETS to app/Assets") }
    let hub = InMemoryHub(simulated: boards)
    let center = ControlCenter(hub: hub)
    var options = ControlServer.Options()
    options.host = lan ? "0.0.0.0" : "127.0.0.1"
    options.port = port
    options.token = token
    if let configPath { options.configPath = URL(fileURLWithPath: (configPath as NSString).expandingTildeInPath) }
    if !quiet { options.log = { line in FileHandle.standardError.write(Data((line + "\n").utf8)) } }
    let server = ControlServer(center: center, options: options)
    do {
        try server.start()
    } catch {
        fail("cannot start: \(error)")
    }
    if demo {
        for card in ControlGallery.sampleCards() where card.kind != .question {
            var json = card.json.object ?? [:]
            json["board"] = .string(hub.boards()[0].id)
            if let image = card.image { json["png"] = .string(PNG.encode(image).base64EncodedString()) }
            _ = try? center.pushCard(.object(json))
        }
        _ = try? center.draw(JSONValue.parse(ControlGallery.sampleDrawing))
        _ = try? center.showPage(board: nil, page: "feed")
    }
    print("glance control API (simulated boards: \(hub.boards().map(\.id).joined(separator: ", ")))")
    print("  url    http://\(options.host):\(server.port)/v1")
    print("  token  \(server.token)")
    if let path = options.configPath { print("  config \(path.path)") }
    print("Try: glancectl notify \"Hello\" \"from the simulator\"; glancectl screenshot --scale 3")
    fflush(stdout)
    signal(SIGINT) { _ in exit(0) }
    signal(SIGTERM) { _ in exit(0) }
    while true { Thread.sleep(forTimeInterval: 3600) }

case "mcp":
    finishArgs()
    let c = client()
    #if os(Windows)
    // Messages end in "\n" alone, so the C runtime must not add "\r". (It has
    // no line buffering and stops the process when asked for it the way the
    // other systems are; the fflush after each line is enough.)
    _ = _setmode(_fileno(stdout), _O_BINARY)
    _ = _setmode(_fileno(stdin), _O_BINARY)
    #else
    setvbuf(stdout, nil, _IOLBF, 0)
    #endif
    let server = MCPServer(client: c, output: { line in
        print(line)
        fflush(stdout)
    }, log: { line in FileHandle.standardError.write(Data((line + "\n").utf8)) })
    server.run()

case "gallery":
    let out = URL(fileURLWithPath: option("--out") ?? "agent-gallery")
    let scale = max(1, Int(option("--scale") ?? "2") ?? 2)
    let only = optionalPositional()
    finishArgs()
    if Assets.shared.root == nil { fail("assets folder not found; set GLANCE_ASSETS") }
    for entry in ControlGallery.galleryEntries where only == nil || entry.id == only {
        let deck = Deck(screens: [entry.make()])
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.render(into: canvas, time: 1, date: Date(timeIntervalSince1970: 1_796_646_480))
        let bitmap = scale == 1 ? canvas.bitmap : canvas.bitmap.scaled(width: Display.width * scale, height: Display.height * scale)
        let url = out.appendingPathComponent("\(entry.id).png")
        do { try PNG.write(bitmap, to: url) } catch { fail("\(error)") }
        print(url.path)
    }

case "wifi": wifiCommand()

case "printer", "printers": printerCommand()

case "overhead": overheadCommand()

case "home": homeCommand()

case "hook", "hooks", "agent", "statusline":
    exit(AgentCLI.main(command: command, arguments: args, host: hostOption, token: tokenOption))

default:
    fail("unknown command \(command)\n\n\(usage)")
}
