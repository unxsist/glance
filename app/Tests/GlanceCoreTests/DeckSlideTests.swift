import Foundation
import XCTest

@testable import GlanceCore

/// The deck's own page slide, and leaving it to a board that scrolls.
final class DeckSlideTests: XCTestCase {
    private func deck() -> Deck {
        Deck(screens: [Gallery.all[1].make(), Gallery.all[3].make(), Gallery.all[6].make()])
    }

    private func render(_ deck: Deck, _ time: Double) -> [UInt32] {
        let canvas = Canvas(width: Display.width, height: Display.height)
        deck.render(into: canvas, time: time, date: Date(timeIntervalSince1970: 1_796_646_480))
        return canvas.bitmap.pixels
    }

    func testSidewaysSlideCanBeLeftToTheBoard() {
        let own = deck(), handed = deck(), plain = deck()
        var asked: [Direction] = []
        handed.onSlide = { asked.append($0); return true }
        own.onSlide = { _ in false }
        let id = Gallery.all[3].id
        plain.show(id)
        let page = render(plain, 10)
        own.show(id, at: 10)
        handed.show(id, at: 10)
        XCTAssertEqual(asked, [.left])
        XCTAssertTrue(render(handed, 10.05) == page, "no transition: the new page at once")
        XCTAssertTrue(render(own, 10.05) != page, "the deck slides it itself")
        XCTAssertTrue(render(own, 10.3) == page)
        // Going back is a slide to the right; up and down are never offered.
        handed.show(Gallery.all[1].id, at: 11)
        XCTAssertEqual(asked, [.left, .right])
        handed.show(id, at: 12, sliding: .up)
        XCTAssertEqual(asked, [.left, .right])
        XCTAssertTrue(render(handed, 12.05) != page, "a vertical slide stays the deck's")
        // Without a time there is no slide to hand over.
        handed.show(Gallery.all[6].id)
        XCTAssertEqual(asked, [.left, .right])
    }

    /// A transition drawn `transitionLead` ahead shows now what it would
    /// otherwise show that much later, and ends that much sooner.
    func testTransitionLead() {
        let a = deck(), b = deck()
        let id = Gallery.all[3].id
        a.show(id, at: 10)
        b.show(id, at: 10)
        b.transitionLead = 0.08
        XCTAssertTrue(render(b, 10.02) == render(a, 10.10))
        XCTAssertTrue(render(b, 10.10) == render(a, 10.18))
        XCTAssertTrue(b.needsFrame(at: 10.11))
        let page = render(a, 10.4)
        XCTAssertTrue(render(b, 10.15) == page, "over at 0.22 s less the lead")
        // Never so far ahead that the slide is one frame.
        let c = deck()
        c.show(id, at: 10)
        c.transitionLead = 5
        XCTAssertTrue(render(c, 10.0) != page)
        XCTAssertTrue(render(c, 10.0) == render(deck().apply { $0.show(id, at: 10) }, 10.0 + Deck.maximumLead))
    }
}

private extension Deck {
    func apply(_ body: (Deck) -> Void) -> Deck {
        body(self)
        return self
    }
}
