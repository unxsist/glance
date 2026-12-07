import GlanceCore
import XCTest

@testable import GlanceControl

final class DrawCommandTests: XCTestCase {
    func parse(_ text: String) -> DrawProgram {
        DrawProgram.parse(try! JSONValue.parse(text))
    }

    func render(_ program: DrawProgram) -> (Bitmap, [DrawIssue]) {
        let canvas = Canvas(width: Display.width, height: Display.height)
        let issues = program.execute(canvas, RenderContext(time: 1))
        return (canvas.bitmap, issues)
    }

    func testEveryOpDecodesAndDraws() {
        let png = PNG.encode(Bitmap(width: 4, height: 4, fill: Color(0xFF0000))).base64EncodedString()
        let program = parse("""
            {"commands": [
              {"op": "clear", "color": "#102030"},
              {"op": "background"},
              {"op": "header", "title": "Hello", "trailing": "1/2"},
              {"op": "rect", "x": 10, "y": 30, "w": 40, "h": 20, "color": "accent", "radius": 4},
              {"op": "rect", "rect": [60, 30, 40, 20], "color": "warn", "fill": false, "chamfer": 5, "width": 2},
              {"op": "gradient", "x": 0, "y": 200, "w": 320, "h": 40, "from": "accent2@0.5", "to": "clear", "horizontal": true},
              {"op": "line", "from": [0, 0], "to": [319, 239], "color": "#fff", "width": 2},
              {"op": "line", "x1": 0, "y1": 239, "x2": 319, "y2": 0},
              {"op": "polyline", "points": [[0, 100], [50, 120], [100, 90]], "closed": true},
              {"op": "polyline", "points": [0, 0, 10, 10, 20, 0]},
              {"op": "polygon", "points": [{"x": 200, "y": 30}, {"x": 240, "y": 30}, {"x": 220, "y": 60}], "color": "ok"},
              {"op": "polygon", "points": [[250, 30], [290, 30], [270, 60]], "fill": false},
              {"op": "circle", "center": [160, 120], "r": 20, "color": "danger"},
              {"op": "circle", "x": 160, "y": 120, "r": 30, "fill": false, "width": 3},
              {"op": "ring", "center": [60, 160], "r": 20, "thickness": 6, "start": 0, "end": 270},
              {"op": "text", "text": "Hi", "x": 160, "y": 100, "font": "heading", "align": "center"},
              {"op": "paragraph", "text": "a b c d e f g", "x": 10, "y": 60, "w": 80, "h": 40, "font": "label-small"},
              {"op": "panel", "x": 100, "y": 140, "w": 100, "h": 60, "title": "p", "tone": "accent2", "highlighted": true},
              {"op": "button", "x": 210, "y": 140, "w": 100, "h": 44, "label": "Go", "tone": "ok"},
              {"op": "bar", "x": 10, "y": 210, "w": 100, "h": 6, "value": 0.5},
              {"op": "sparkline", "x": 120, "y": 200, "w": 80, "h": 30, "values": [1, 3, 2, 5]},
              {"op": "gauge", "center": [260, 200], "r": 20, "value": 0.7, "label": "70"},
              {"op": "badge", "x": 10, "y": 10, "text": "new", "tone": "warn"},
              {"op": "dot", "x": 300, "y": 10, "tone": "ok"},
              {"op": "stat", "x": 10, "y": 120, "label": "cost", "value": "$4"},
              {"op": "image", "png": "\(png)", "x": 300, "y": 220, "w": 16, "h": 16},
              {"op": "pixels", "x": 0, "y": 0, "scale": 2, "rows": ["#.#", ".#."], "palette": {"#": "accent"}},
              {"op": "scanlines", "opacity": 0.2}
            ]}
            """)
        XCTAssertEqual(program.issues, [], "\(program.issues)")
        XCTAssertEqual(program.commands.count, 28)
        let (bitmap, issues) = render(program)
        XCTAssertEqual(issues, [])
        // The red image landed where asked.
        XCTAssertEqual(bitmap[308, 228].r, 255)
    }

    func testColours() {
        XCTAssertEqual(ColorSpec.parse("#fff"), .rgba(Color(0xFFFFFF)))
        XCTAssertEqual(ColorSpec.parse("#00E5FF"), .rgba(Color(0x00E5FF)))
        XCTAssertEqual(ColorSpec.parse("#00e5ff80"), .rgba(Color(0x00E5FF, alpha: 0x80)))
        XCTAssertEqual(ColorSpec.parse("accent@0.5"), .role("accent", alpha: 0.5))
        XCTAssertEqual(ColorSpec.parse("textDim"), .role("dim", alpha: 1))
        XCTAssertEqual(ColorSpec.parse("error"), .role("danger", alpha: 1))
        XCTAssertNil(ColorSpec.parse("#12345"))
        XCTAssertNil(ColorSpec.parse("chartreuse"))
        XCTAssertNil(ColorSpec.parse("accent@x"))
        XCTAssertEqual(ColorSpec.parse("warn")?.resolve(.neon), Theme.neon.warn)
        XCTAssertEqual(ColorSpec.parse("warn")?.resolve(.amber), Theme.amber.warn)
    }

    func testBadCommandsAreReportedAndSkipped() {
        let program = parse("""
            [
              {"op": "rect", "x": 1, "y": 2, "w": 3, "h": 4},
              {"op": "explode"},
              {"x": 1},
              "not an object",
              {"op": "circle", "center": [10, 10]},
              {"op": "text", "text": "hi", "x": 5, "y": 5, "colour": "red"},
              {"op": "rect", "x": 0, "y": 0, "w": 10, "h": 10, "color": "nope"},
              {"op": "text", "text": "hi", "x": 5, "y": 5, "font": "comic-sans"},
              {"op": "line", "from": [0, 0], "to": "there"},
              {"op": "rect", "x": 99999, "y": 0, "w": 10, "h": 10},
              {"op": "bar", "x": 0, "y": 0, "w": 10, "h": 5, "value": 3}
            ]
            """)
        func messages(_ i: Int) -> [String] { program.issues.filter { $0.index == i }.map(\.message) }
        XCTAssertEqual(messages(0), [])
        XCTAssertTrue(messages(1).first?.contains("unknown op \"explode\"") == true)
        XCTAssertEqual(messages(2), ["missing op"])
        XCTAssertEqual(messages(3), ["each command must be a JSON object"])
        XCTAssertEqual(messages(4), ["missing r"])
        XCTAssertEqual(messages(5), ["ignored unknown field colour"])
        XCTAssertTrue(messages(6).first?.contains("is not a colour") == true)
        XCTAssertTrue(messages(7).first?.contains("font \"comic-sans\" unknown") == true)
        XCTAssertEqual(messages(8), ["to must be [x, y]"])
        XCTAssertTrue(messages(9).first?.contains("out of range") == true)
        XCTAssertTrue(messages(10).first?.contains("clamped") == true)
        // Kept: 0, 5, 6 (default colour), 7 (default font), 9 (clamped), 10 (clamped).
        XCTAssertEqual(program.commands.map(\.op), ["rect", "text", "rect", "text", "rect", "bar"])
        XCTAssertEqual(render(program).1, [])
    }

    func testNotAList() {
        let program = DrawProgram.parse(["hello": 1])
        XCTAssertEqual(program.commands.count, 0)
        XCTAssertEqual(program.issues.count, 1)
    }

    func testCountCaps() {
        let many = JSONValue.array((0..<1500).map { _ in ["op": "dot", "x": 1, "y": 1] })
        let program = DrawProgram.parse(many)
        XCTAssertEqual(program.commands.count, DrawLimits.commands)
        XCTAssertTrue(program.issues.contains { $0.message.contains("1500 commands") })

        let points = JSONValue.array((0..<2000).map { i in [JSONValue(i % 320), JSONValue(i % 240)] })
        let poly = DrawProgram.parse([["op": "polyline", "points": points]])
        guard case .polyline(let p, _, _, _) = poly.commands.first else { return XCTFail() }
        XCTAssertEqual(p.count, DrawLimits.points)

        let long = String(repeating: "x", count: 5000)
        let text = DrawProgram.parse([["op": "text", "text": .string(long), "x": 0, "y": 0]])
        guard case .text(let s, _, _, _, _, _) = text.commands.first else { return XCTFail() }
        XCTAssertEqual(s.count, DrawLimits.textLength)
    }

    /// Extreme but valid input must stay cheap: huge shapes are clipped and the
    /// total cost is capped.
    func testExpensiveDrawingsAreBounded() {
        var commands: [JSONValue] = []
        for i in 0..<400 {
            commands.append(["op": "line", "from": [-2000, -2000], "to": [2000, JSONValue(2000 - i)], "width": 32])
            commands.append(["op": "circle", "center": [160, 120], "r": 400])
            commands.append(["op": "gauge", "center": [160, 120], "r": 400, "value": 0.5])
        }
        let program = DrawProgram.parse(.array(commands))
        let start = Date()
        let (_, issues) = render(program)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertTrue(issues.first?.message.contains("too expensive") == true)
    }

    func testOffscreenShapesDoNothing() {
        let program = parse("""
            [{"op": "circle", "center": [-1900, -1900], "r": 400},
             {"op": "line", "from": [-2000, 5], "to": [-1000, 5]},
             {"op": "panel", "x": 1500, "y": 0, "w": 400, "h": 400},
             {"op": "pixels", "x": -2000, "y": -2000, "rows": ["##"], "palette": {"#": "accent"}}]
            """)
        let canvas = Canvas(width: Display.width, height: Display.height, fill: .black)
        program.execute(canvas, RenderContext())
        XCTAssertTrue(canvas.bitmap.pixels.allSatisfy { $0 == Color.black.packed })
    }

    func testLineClipping() {
        XCTAssertNil(DrawCommand.clipLine(Point(-2000, -2000), Point(-1000, -2000)))
        let (a, b) = DrawCommand.clipLine(Point(-2000, 100), Point(2000, 100))!
        XCTAssertEqual(a, Point(DrawCommand.lineBounds.x, 100))
        XCTAssertEqual(b, Point(DrawCommand.lineBounds.maxX, 100))
    }

    /// Random junk never traps; whatever survives parsing executes.
    func testFuzz() {
        var rng = SystemRandomNumberGenerator()
        let ops: [JSONValue] = (MCPTools.opNames + ["bogus", 3, .null])
        let keys = ["x", "y", "w", "h", "r", "value", "values", "points", "from", "to", "text", "color", "tone", "font", "rows", "palette",
                    "png", "fit", "center", "width", "start", "end", "segments", "scale", "fill", "align", "maxWidth", "rect", "thickness"]
        func junk(_ depth: Int) -> JSONValue {
            switch Int.random(in: 0..<9, using: &rng) {
            case 0: return .null
            case 1: return .bool(Bool.random(using: &rng))
            case 2: return .number(Double(Int.random(in: -100_000...100_000, using: &rng)))
            case 3: return .number([Double.greatestFiniteMagnitude, -1e300, 0.5, 1e-9][Int.random(in: 0..<4, using: &rng)])
            case 4: return .string(["", "#fff", "accent@2", "body", "#", "\u{0}", String(repeating: "é", count: 50)][Int.random(in: 0..<7, using: &rng)])
            case 5 where depth < 3: return .array((0..<Int.random(in: 0..<6, using: &rng)).map { _ in junk(depth + 1) })
            case 6 where depth < 3: return .object(Dictionary((0..<Int.random(in: 0..<4, using: &rng)).map { _ in (keys.randomElement(using: &rng)!, junk(depth + 1)) }, uniquingKeysWith: { a, _ in a }))
            default: return .number(Double(Int.random(in: -50...400, using: &rng)))
            }
        }
        for _ in 0..<300 {
            var commands: [JSONValue] = []
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                var o: [String: JSONValue] = ["op": ops.randomElement(using: &rng)!]
                for _ in 0..<Int.random(in: 0...8, using: &rng) { o[keys.randomElement(using: &rng)!] = junk(0) }
                commands.append(.object(o))
            }
            let program = DrawProgram.parse(.array(commands))
            _ = render(program)
        }
    }

    func testCodableRoundTrip() throws {
        let program = DrawProgram.parse(try JSONValue.parse(ControlGallery.sampleDrawing))
        XCTAssertEqual(program.issues, [])
        let data = try JSONEncoder().encode(program.commands)
        let decoded = try JSONDecoder().decode([DrawCommand].self, from: data)
        XCTAssertEqual(decoded, program.commands)
        XCTAssertThrowsError(try JSONDecoder().decode(DrawCommand.self, from: Data(#"{"op":"nope"}"#.utf8)))
    }

    func testSamplesHaveNoIssues() throws {
        for sample in [ControlGallery.sampleDrawing, ControlGallery.samplePixelArt] {
            let program = DrawProgram.parse(try JSONValue.parse(sample))
            XCTAssertEqual(program.issues, [])
            XCTAssertEqual(render(program).1, [])
        }
    }

    func testCanvasScreenRedrawsForTheme() {
        let screen = AgentCanvasScreen()
        screen.show(parse(#"[{"op":"clear","color":"accent"}]"#))
        let canvas = Canvas(width: Display.width, height: Display.height)
        screen.draw(canvas, RenderContext(theme: .neon))
        XCTAssertEqual(canvas.bitmap[5, 5], Theme.neon.accent)
        screen.draw(canvas, RenderContext(theme: .amber))
        XCTAssertEqual(canvas.bitmap[5, 5], Theme.amber.accent)
    }

    func testJSONParser() throws {
        let v = try JSONValue.parse(#" {"a": [1, 2.5, -3e2, true, false, null, "x\"\né😀"], "b": {}} "#)
        XCTAssertEqual(v["a"]?.array?.count, 7)
        XCTAssertEqual(v["a"]?.array?[3], .bool(true))
        XCTAssertEqual(v["a"]?.array?[2], .number(-300))
        XCTAssertEqual(v["a"]?.array?[6], .string("x\"\né😀"))
        XCTAssertEqual(try JSONValue.parse(v.serialized()), v)
        for bad in ["", "{", "[1,]", "{\"a\" 1}", "tru", "\"abc", "[1] 2", String(repeating: "[", count: 100) + String(repeating: "]", count: 100)] {
            XCTAssertThrowsError(try JSONValue.parse(bad), bad)
        }
    }
}
