import Foundation
import GlanceCore

/// Sample screens for the simulator and docs. Append `ControlGallery.galleryEntries`
/// to `Gallery.all` to make them renderable with `glance-sim`.
public enum ControlGallery {
    /// The simulator renders at this wall-clock time; sample cards are dated just before it.
    static let renderDate = Date(timeIntervalSince1970: 1_796_646_480)

    public static var galleryEntries: [Gallery.Entry] {
        [
            Gallery.Entry("agent-feed", "Agent feed: a notification on top of a stack of cards") { AgentFeedScreen(feed: sampleFeed(top: .notification)) },
            Gallery.Entry("agent-feed-progress", "Agent feed: a progress card") { AgentFeedScreen(feed: sampleFeed(top: .progress)) },
            Gallery.Entry("agent-feed-question", "Agent feed: a question with four answers") { AgentFeedScreen(feed: sampleFeed(top: .question)) },
            Gallery.Entry("agent-feed-metric", "Agent feed: a metric card with a chart") { AgentFeedScreen(feed: sampleFeed(top: .metric)) },
            Gallery.Entry("agent-feed-image", "Agent feed: an image card") { AgentFeedScreen(feed: sampleFeed(top: .image)) },
            Gallery.Entry("agent-feed-empty", "Agent feed with no cards") { AgentFeedScreen() },
            Gallery.Entry("agent-canvas", "Agent canvas: a deploy pipeline drawn with draw commands") {
                AgentCanvasScreen(program: DrawProgram.parse((try? JSONValue.parse(sampleDrawing)) ?? []), source: "sample")
            },
            Gallery.Entry("agent-canvas-pixels", "Agent canvas: pixel art and a poster") {
                AgentCanvasScreen(program: DrawProgram.parse((try? JSONValue.parse(samplePixelArt)) ?? []), source: "sample")
            },
        ]
    }

    static func ago(_ seconds: Double) -> Date { renderDate.addingTimeInterval(-seconds) }

    /// Sample cards; `top` is the one shown large.
    public static func sampleCards() -> [Card] {
        var cards: [Card] = []
        cards.append(Card(id: "n1", kind: .notification, title: "Tests passed on main", body: "412 passed, 3 skipped in 48 s. Coverage up 0.4 % to 81.2 %.",
                          tone: .ok, icon: "check", source: "claude · api", created: ago(42)))
        cards.append(Card(id: "p1", kind: .progress, title: "Building release 2.4.0", tone: .accent, source: "codex · app",
                          value: 0.64, detail: "step 5 of 8: linking arm64", created: ago(300)))
        var question = Card(id: "q1", kind: .question, title: "Deploy api to production?", body: "Staging is green. 3 migrations pending.",
                            tone: .warn, source: "opencode · infra", options: ["Deploy", "Staging only", "Wait", "Cancel"], created: ago(20))
        question.expires = renderDate.addingTimeInterval(100)
        cards.append(question)
        cards.append(Card(id: "m1", kind: .metric, title: "p95 latency", tone: .accent2, source: "watchdog",
                          values: [182, 176, 190, 210, 205, 188, 170, 164, 171, 158, 149, 152, 140, 138, 131, 129], unit: "ms", created: ago(600)))
        cards.append(Card(id: "i1", kind: .image, title: "Screenshot", body: "New login page, dark mode", tone: .accent, source: "claude · web",
                          image: sampleImage(), created: ago(900)))
        return cards
    }

    static func sampleFeed(top: Card.Kind) -> AgentFeed {
        var cards = sampleCards()
        if let i = cards.firstIndex(where: { $0.kind == top }) {
            let card = cards.remove(at: i)
            cards.insert(card, at: 0)
        }
        // AgentFeed keeps newest first; insert oldest first.
        let feed = AgentFeed()
        for card in cards.reversed() { feed.upsert(card) }
        return feed
    }

    /// A generated picture standing in for an agent's screenshot.
    static func sampleImage() -> Bitmap {
        let c = Canvas(width: 200, height: 125, fill: Color(0x101826))
        c.gradient(Rect(0, 0, 200, 125), from: Color(0x1B2B4A), to: Color(0x0A0F1A))
        c.fillRounded(Rect(55, 20, 90, 85), radius: 8, Color(0x18233A))
        c.fillRounded(Rect(65, 32, 70, 10), radius: 3, Color(0x2E4A70))
        c.fillRounded(Rect(65, 50, 70, 10), radius: 3, Color(0x2E4A70))
        c.fillRounded(Rect(65, 72, 70, 18), radius: 4, Color(0x00B8D9))
        c.fillCircle(center: Point(100, 12), radius: 6, Color(0xFF2BD6))
        return c.bitmap
    }

    /// A deploy pipeline diagram: the kind of status poster an agent draws.
    public static let sampleDrawing = """
        {"commands": [
          {"op": "header", "title": "Deploy api", "trailing": "v2.4.0"},
          {"op": "text", "text": "PIPELINE", "x": 10, "y": 30, "font": "tiny", "color": "dim"},
          {"op": "line", "from": [52, 62], "to": [96, 62], "color": "ok", "width": 2},
          {"op": "line", "from": [138, 62], "to": [182, 62], "color": "ok", "width": 2},
          {"op": "line", "from": [224, 62], "to": [268, 62], "color": "edge", "width": 2},
          {"op": "rect", "x": 10, "y": 42, "w": 42, "h": 40, "color": "ok@0.15", "chamfer": 5},
          {"op": "rect", "x": 10, "y": 42, "w": 42, "h": 40, "color": "ok", "fill": false, "chamfer": 5},
          {"op": "text", "text": "BUILD", "x": 31, "y": 49, "font": "tiny", "color": "ok", "align": "center"},
          {"op": "text", "text": "OK", "x": 31, "y": 60, "font": "labelBold", "color": "text", "align": "center"},
          {"op": "rect", "x": 96, "y": 42, "w": 42, "h": 40, "color": "ok@0.15", "chamfer": 5},
          {"op": "rect", "x": 96, "y": 42, "w": 42, "h": 40, "color": "ok", "fill": false, "chamfer": 5},
          {"op": "text", "text": "TEST", "x": 117, "y": 49, "font": "tiny", "color": "ok", "align": "center"},
          {"op": "text", "text": "412", "x": 117, "y": 60, "font": "labelBold", "color": "text", "align": "center"},
          {"op": "rect", "x": 182, "y": 42, "w": 42, "h": 40, "color": "warn@0.18", "chamfer": 5},
          {"op": "rect", "x": 182, "y": 42, "w": 42, "h": 40, "color": "warn", "fill": false, "chamfer": 5, "width": 2},
          {"op": "text", "text": "STAGE", "x": 203, "y": 49, "font": "tiny", "color": "warn", "align": "center"},
          {"op": "text", "text": "64%", "x": 203, "y": 60, "font": "labelBold", "color": "text", "align": "center"},
          {"op": "rect", "x": 268, "y": 42, "w": 42, "h": 40, "color": "edge", "fill": false, "chamfer": 5},
          {"op": "text", "text": "PROD", "x": 289, "y": 49, "font": "tiny", "color": "dim", "align": "center"},
          {"op": "text", "text": "--", "x": 289, "y": 60, "font": "labelBold", "color": "dim", "align": "center"},
          {"op": "panel", "x": 8, "y": 94, "w": 150, "h": 104, "title": "error rate", "tone": "accent2"},
          {"op": "sparkline", "x": 20, "y": 112, "w": 128, "h": 40, "tone": "accent2",
           "values": [4, 5, 3, 6, 8, 7, 5, 4, 3, 3, 2, 3, 2, 1, 2, 1, 1, 1]},
          {"op": "stat", "x": 22, "y": 157, "label": "now", "value": "0.1%", "tone": "ok"},
          {"op": "stat", "x": 88, "y": 157, "label": "peak", "value": "0.8%", "tone": "warn"},
          {"op": "panel", "x": 164, "y": 94, "w": 148, "h": 104, "title": "rollout", "tone": "warn"},
          {"op": "gauge", "center": [204, 150], "r": 30, "value": 0.64, "tone": "warn", "label": "64"},
          {"op": "text", "text": "canary", "x": 244, "y": 118, "font": "small", "color": "dim"},
          {"op": "text", "text": "3 / 5 pods", "x": 244, "y": 132, "font": "small", "color": "text"},
          {"op": "badge", "x": 244, "y": 152, "text": "healthy", "tone": "ok"},
          {"op": "dot", "x": 250, "y": 180, "tone": "ok"},
          {"op": "text", "text": "eu-west", "x": 260, "y": 174, "font": "small", "color": "text"},
          {"op": "paragraph", "text": "Next: promote to prod after 10 min of clean canary.", "x": 10, "y": 204, "w": 300, "h": 30,
           "font": "labelSmall", "color": "dim"}
        ]}
        """

    /// Pixel art plus big type: what a playful agent might put up after a win.
    public static let samplePixelArt = """
        {"commands": [
          {"op": "clear", "color": "background"},
          {"op": "gradient", "x": 0, "y": 150, "w": 320, "h": 90, "from": "accent2@0.0", "to": "accent2@0.35"},
          {"op": "line", "from": [0, 200], "to": [319, 200], "color": "accent2@0.6"},
          {"op": "line", "from": [160, 150], "to": [0, 239], "color": "accent2@0.35"},
          {"op": "line", "from": [160, 150], "to": [319, 239], "color": "accent2@0.35"},
          {"op": "line", "from": [160, 150], "to": [80, 239], "color": "accent2@0.35"},
          {"op": "line", "from": [160, 150], "to": [240, 239], "color": "accent2@0.35"},
          {"op": "circle", "center": [160, 128], "r": 46, "color": "warn@0.25"},
          {"op": "circle", "center": [160, 128], "r": 38, "color": "warn"},
          {"op": "rect", "x": 110, "y": 128, "w": 100, "h": 4, "color": "background"},
          {"op": "rect", "x": 110, "y": 138, "w": 100, "h": 3, "color": "background"},
          {"op": "rect", "x": 110, "y": 147, "w": 100, "h": 2, "color": "background"},
          {"op": "rect", "x": 0, "y": 150, "w": 320, "h": 1, "color": "accent2"},
          {"op": "pixels", "x": 22, "y": 104, "scale": 4, "palette": {"#": "accent", "o": "warn", "x": "danger", "w": "text"},
           "rows": [
             "...####...",
             "..######..",
             ".##w##w##.",
             ".########.",
             "..#o##o#..",
             "...####...",
             "..#.##.#..",
             ".#..xx..#."
           ]},
          {"op": "pixels", "x": 258, "y": 104, "scale": 4, "palette": {"#": "ok", "o": "warn", "w": "text"},
           "rows": [
             "..#....#..",
             "...#..#...",
             "..######..",
             ".##w##w##.",
             "##########",
             "#.######.#",
             "#.#....#.#",
             "...#..#..."
           ]},
          {"op": "text", "text": "ALL GREEN", "x": 160, "y": 24, "font": "displayLarge", "color": "text", "align": "center"},
          {"op": "text", "text": "412 tests · 0 failures", "x": 160, "y": 66, "font": "label", "color": "accent", "align": "center"},
          {"op": "badge", "x": 252, "y": 216, "text": "claude", "tone": "accent2"},
          {"op": "scanlines", "opacity": 0.15}
        ]}
        """
}
