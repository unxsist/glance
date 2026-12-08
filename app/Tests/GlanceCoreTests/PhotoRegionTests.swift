import XCTest

@testable import GlanceCore

final class PhotoRegionTests: XCTestCase {
    func testMarksAreClippedAndCarriedByDrawAndCopy() {
        let picture = Canvas(width: 100, height: 80)
        picture.markPhoto(Rect(10, 10, 200, 200))
        XCTAssertEqual(picture.bitmap.photoRegions, [Rect(10, 10, 90, 70)])
        XCTAssertEqual(picture.bitmap.copy().photoRegions, picture.bitmap.photoRegions)

        // Drawn at an offset, then partly off screen.
        let screen = Canvas(width: 320, height: 240)
        screen.draw(picture.bitmap, at: Point(50, 20))
        XCTAssertEqual(screen.bitmap.photoRegions, [Rect(60, 30, 90, 70)])
        screen.draw(picture.bitmap, at: Point(280, 200))
        XCTAssertEqual(screen.bitmap.photoRegions.last, Rect(290, 210, 30, 30))
        // A source rect picks part of the picture.
        let part = Canvas(width: 320, height: 240)
        part.draw(picture.bitmap, at: Point(0, 0), source: Rect(20, 20, 40, 40))
        XCTAssertEqual(part.bitmap.photoRegions, [Rect(0, 0, 40, 40)])
        // A clip limits marks.
        let clipped = Canvas(width: 320, height: 240)
        clipped.withClip(Rect(0, 0, 70, 240)) { clipped.markPhoto(Rect(50, 50, 100, 100)) }
        XCTAssertEqual(clipped.bitmap.photoRegions, [Rect(50, 50, 20, 100)])
    }

    func testMarkExactCutsHolesAndClearForgets() {
        let c = Canvas(width: 320, height: 240)
        c.markPhoto(Rect(0, 0, 100, 100))
        c.markExact(Rect(20, 30, 10, 10))
        let regions = c.bitmap.photoRegions
        XCTAssertEqual(regions.reduce(0) { $0 + $1.w * $1.h }, 100 * 100 - 100)
        for r in regions { XCTAssertTrue(r.intersection(Rect(20, 30, 10, 10)).isEmpty) }
        c.withClip(Rect(0, 0, 50, 240)) { c.clear() }
        XCTAssertTrue(c.bitmap.photoRegions.allSatisfy { $0.x >= 50 })
        c.clear()
        XCTAssertEqual(c.bitmap.photoRegions, [])
    }
}
