import Foundation
import GlanceCore
import XCTest

@testable import GlanceControl

final class FeedTests: XCTestCase {
    func testOptionTargetsAreBigAndInsideTheCard() {
        for count in 1...4 {
            let rects = AgentFeedScreen.optionRects(count: count, in: AgentFeedScreen.contentRect)
            XCTAssertEqual(rects.count, count)
            for (i, r) in rects.enumerated() {
                XCTAssertGreaterThanOrEqual(r.h, 44)
                XCTAssertGreaterThanOrEqual(r.w, 100)
                XCTAssertEqual(r.intersection(AgentFeedScreen.contentRect), r)
                for other in rects[(i + 1)...] { XCTAssertTrue(r.intersection(other).isEmpty) }
            }
        }
    }

    func testGestures() {
        let feed = ControlGallery.sampleFeed(top: .notification)
        let screen = AgentFeedScreen(feed: feed)
        let context = RenderContext()
        let count = feed.cards.count
        XCTAssertTrue(screen.handle(.swipe(.up, from: Point(160, 120)), context))
        XCTAssertEqual(feed.selected, 1)
        XCTAssertTrue(screen.handle(.swipe(.down, from: Point(160, 120)), context))
        XCTAssertFalse(screen.handle(.swipe(.down, from: Point(160, 120)), context), "already at the newest")

        var dismissed: [String] = []
        feed.onDismiss = { dismissed.append($0) }
        let top = feed.current!.id
        XCTAssertTrue(screen.handle(.tap(Point(160, 120)), context))
        XCTAssertEqual(dismissed, [top])
        XCTAssertEqual(feed.cards.count, count - 1)
        XCTAssertFalse(screen.handle(.tap(Point(160, 5)), context), "taps on the header do nothing")
        XCTAssertTrue(screen.handle(.longPress(Point(160, 120)), context))
        XCTAssertEqual(feed.cards.count, count - 2)
    }

    func testQuestionTapAnswers() {
        let feed = ControlGallery.sampleFeed(top: .question)
        let screen = AgentFeedScreen(feed: feed)
        var answers: [(String, Int?)] = []
        feed.onAnswer = { answers.append(($0, $1)) }
        // Tapping the prompt area does not dismiss a question.
        XCTAssertFalse(screen.handle(.tap(Point(160, 60)), RenderContext()))
        let rect = AgentFeedScreen.optionRects(count: 4, in: AgentFeedScreen.contentRect)[3]
        XCTAssertTrue(screen.handle(.tap(Point(rect.midX, rect.midY)), RenderContext()))
        XCTAssertEqual(answers.first?.0, "q1")
        XCTAssertEqual(answers.first?.1, 3)
        XCTAssertNil(feed.card("q1"))
    }

    func testEveryCardKindRenders() {
        for kind in Card.Kind.allCases {
            let screen = AgentFeedScreen(feed: ControlGallery.sampleFeed(top: kind))
            let canvas = Canvas(width: Display.width, height: Display.height)
            screen.draw(canvas, RenderContext(time: 1, date: ControlGallery.renderDate))
            XCTAssertEqual(screen.feed.current?.kind, kind)
        }
        // Indeterminate progress animates; static cards do not.
        let feed = AgentFeed()
        feed.upsert(Card(id: "p", kind: .progress, title: "x", value: nil))
        XCTAssertGreaterThan(AgentFeedScreen(feed: feed).framesPerSecond, 0)
        feed.upsert(Card(id: "n", kind: .notification, title: "x"))
        XCTAssertEqual(AgentFeedScreen(feed: feed).framesPerSecond, 0)
    }

    func testFeedCapKeepsQuestions() {
        let feed = AgentFeed()
        feed.upsert(Card(id: "q", kind: .question, title: "?", options: ["a"]))
        for i in 0..<50 { feed.upsert(Card(id: "n\(i)", kind: .notification, title: "n")) }
        XCTAssertEqual(feed.cards.count, Card.Limits.cardsPerBoard)
        XCTAssertNotNil(feed.card("q"))
    }

    func testCardFieldValidation() {
        var card = Card(id: "c", kind: .progress, title: "t")
        var issues: [String] = []
        card.apply(["value": 150, "tone": "bogus", "options": ["a", "b", "c", "d", "e"], "title": 5], issues: &issues)
        XCTAssertEqual(card.value, 1)
        XCTAssertEqual(card.options.count, 4)
        XCTAssertEqual(card.title, "t")
        XCTAssertEqual(issues.count, 3)
    }
}
