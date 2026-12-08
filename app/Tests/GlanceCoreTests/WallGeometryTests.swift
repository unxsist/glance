import XCTest

@testable import GlanceCore

/// Where each board's picture sits on a wall, and cutting a wall picture
/// into the boards' parts.
final class WallGeometryTests: XCTestCase {
    let outline = BoardOutline.esp32_2432S024
    var pitch: Double { outline.width }

    func row(_ ids: [String], flipped: Set<String> = [], spacing: Double = 0) -> WallGeometry {
        WallGeometry(WallLayout(rows: [ids.map { Optional($0) }], flipped: flipped, spacingX: spacing))
    }

    func testThreeTouchingBoardsInARow() {
        let g = row(["a", "b", "c"])
        XCTAssertEqual(g.boards, ["a", "b", "c"])
        XCTAssertEqual(g.screens["a"], Rect(0, 0, 320, 240))
        // The gap between pictures is the board outline minus the glass.
        let gap = Int((outline.width - 320).rounded())
        XCTAssertEqual(gap, 159)
        // Pictures land on whole pixels: the gaps are 159 and 158 (478.5 px a board).
        XCTAssertEqual(g.gap(from: "a", to: "b"), gap)
        XCTAssertEqual(g.gap(from: "b", to: "c"), gap - 1)
        XCTAssertEqual(g.width, 2 * 479 + 320 - 1, "1277 px: three pictures and two gaps")
        XCTAssertEqual(g.height, 240)
        // Gap in millimetres: the board margins on either side.
        let mm = Double(gap) * BoardOutline.millimetresPerPixel
        XCTAssertEqual(mm, 24.3, accuracy: 0.1)
    }

    func testSpacingWidensTheGap() {
        let tight = row(["a", "b"]), apart = row(["a", "b"], spacing: 10)
        let extra = apart.gap(from: "a", to: "b")! - tight.gap(from: "a", to: "b")!
        XCTAssertEqual(Double(extra), 10 / BoardOutline.millimetresPerPixel, accuracy: 1)
        // Overlapping edges (a negative spacing) bring them closer.
        XCTAssertLessThan(row(["a", "b"], spacing: -3).gap(from: "a", to: "b")!, tight.gap(from: "a", to: "b")!)
    }

    func testAFlippedBoardSwapsItsMargins() {
        let plain = row(["a", "b", "c"])
        let turned = row(["a", "b", "c"], flipped: ["b"])
        let m = outline.margins(flipped: false), f = outline.margins(flipped: true)
        XCTAssertEqual(m.left, f.right)
        XCTAssertEqual(m.top, f.bottom)
        // The middle picture moves left by the difference of the margins.
        let shift = Double(plain.screens["b"]!.x - turned.screens["b"]!.x)
        XCTAssertEqual(shift, m.left - m.right, accuracy: 1)
        XCTAssertEqual(turned.slot("b")?.flipped, true)
        // ...and down by the difference of top and bottom.
        XCTAssertEqual(turned.screens["b"]!.y - turned.screens["a"]!.y, Int((m.bottom - m.top).rounded()))
        // The boards themselves stay where they are.
        XCTAssertEqual(plain.outlines["c"]!.x, turned.outlines["c"]!.x, accuracy: 0.001)
    }

    func testCutGivesEachBoardItsOwnPart() {
        let g = row(["a", "b", "c"])
        let wall = Bitmap(width: g.width, height: g.height, fill: .black)
        let canvas = Canvas(wall)
        for (i, id) in g.boards.enumerated() {
            let r = g.screens[id]!
            canvas.fill(Rect(r.x + 10, r.y + 20, 5, 5), Color(r: UInt8(50 * (i + 1)), g: 0, b: 0))
        }
        // A photo straddling a, b's gap and b.
        wall.photoRegions = [Rect(200, 50, 400, 100)]
        for (i, id) in g.boards.enumerated() {
            let part = try! XCTUnwrap(g.cut(wall, for: id))
            XCTAssertEqual(part.width, 320)
            XCTAssertEqual(part.height, 240)
            XCTAssertEqual(part[12, 22], Color(r: UInt8(50 * (i + 1)), g: 0, b: 0))
            XCTAssertEqual(part[0, 0], .black)
        }
        XCTAssertEqual(g.cut(wall, for: "a")!.photoRegions, [Rect(200, 50, 120, 100)])
        XCTAssertEqual(g.cut(wall, for: "b")!.photoRegions, [Rect(0, 50, 600 - 479, 100)])
        XCTAssertEqual(g.cut(wall, for: "c")!.photoRegions, [])
        XCTAssertNil(g.cut(wall, for: "nope"))
    }

    func testTouchMapsBetweenBoardAndWall() {
        let g = WallGeometry(WallLayout(rows: [["a", "b"], ["c", "d"]], flipped: ["d"]))
        for id in g.boards {
            for p in [Point(0, 0), Point(319, 239), Point(160, 7)] {
                let w = try! XCTUnwrap(g.toWall(id, p))
                let back = try! XCTUnwrap(g.toBoard(w))
                XCTAssertEqual(back.board, id)
                XCTAssertEqual(back.point, p)
            }
        }
        // Behind a bezel there is no board.
        let a = g.screens["a"]!
        XCTAssertNil(g.toBoard(Point(a.maxX + 5, a.y + 10)))
        XCTAssertEqual(g.toWall("b", Point(0, 0)), Point(g.screens["b"]!.x, g.screens["b"]!.y))
        XCTAssertNil(g.toWall("zz", Point(0, 0)))
    }

    func testAMissingPlaceKeepsTheOthersWhereTheyAre() {
        let full = WallGeometry(WallLayout(rows: [["a", "b"], ["c", "d"]]))
        let holed = WallGeometry(WallLayout(rows: [["a", "b"], ["c", nil]]))
        XCTAssertEqual(holed.boards, ["a", "b", "c"])
        for id in holed.boards { XCTAssertEqual(holed.screens[id], full.screens[id]) }
        XCTAssertEqual(holed.layout.columns, 2)
        XCTAssertEqual(holed.layout.rows, 2)
        // Without the first board, the canvas starts at the next one.
        let noFirst = WallGeometry(WallLayout(slots: full.layout.slots.filter { $0.board != "a" }))
        XCTAssertEqual(noFirst.screens["b"]?.y, 0)
        XCTAssertEqual(noFirst.screens["c"]?.x, 0)
        XCTAssertEqual(noFirst.gap(from: "c", to: "d"), full.gap(from: "c", to: "d"))
    }

    func testNeighboursNearestFirst() {
        let g = row(["a", "b", "c", "d"])
        XCTAssertEqual(g.neighbours(of: "b").prefix(2).sorted(), ["a", "c"])
        XCTAssertEqual(g.neighbours(of: "a"), ["b", "c", "d"])
        let grid = WallGeometry(WallLayout(rows: [["a", "b"], ["c", "d"]]))
        XCTAssertEqual(grid.neighbours(of: "a").last, "d", "the diagonal is furthest")
    }

    func testWallPictureDrawsBoardsInTheirPlaces() {
        let g = row(["a", "b"])
        let parts = ["a": Bitmap(width: 320, height: 240, fill: Color(0xFF0000)), "b": Bitmap(width: 320, height: 240, fill: Color(0x0000FF))]
        let bare = WallPicture.render(parts: parts, geometry: g, bezel: nil, scale: 1)
        let m = 8 // the desk around the wall
        XCTAssertEqual(bare.width, g.width + 2 * m)
        XCTAssertEqual(bare[m + 5, m + 5], Color(0xFF0000))
        XCTAssertEqual(bare[m + g.screens["b"]!.x + 5, m + 5], Color(0x0000FF))
        XCTAssertNotEqual(bare[m + g.screens["a"]!.maxX + 10, m + 5], Color(0xFF0000), "the gap is not picture")
        // A missing board stays dark.
        let missing = WallPicture.render(parts: ["a": parts["a"]!], geometry: g, bezel: nil, scale: 1)
        XCTAssertNotEqual(missing[m + g.screens["b"]!.x + 5, m + 5], Color(0x0000FF))
        // At 3x everything is three times as big.
        XCTAssertEqual(WallPicture.render(parts: parts, geometry: g, bezel: nil, scale: 3).width, 3 * (g.width + 2 * m))
    }

    /// A straight line drawn across the wall canvas lands on each board
    /// where the physical line would: the same slope across the bezel.
    func testALineCrossingTheBezelsStaysStraight() {
        let g = row(["a", "b", "c"], flipped: ["b"])
        let wall = Canvas(width: g.width, height: g.height)
        // y = 20 + x / 8 across the whole canvas.
        for x in 0..<g.width { wall.fill(Rect(x, 20 + x / 8, 1, 1), .white) }
        for id in g.boards {
            let r = g.screens[id]!
            let part = g.cut(wall.bitmap, for: id)!
            for bx in stride(from: 0, to: 320, by: 40) {
                XCTAssertEqual(part[bx, 20 + (r.x + bx) / 8 - r.y], .white, "\(id) at x \(bx)")
            }
        }
    }
}
