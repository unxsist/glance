import Foundation
import GlanceCockpit
import GlanceCore
import XCTest

@testable import GlanceScreens

/// The limits page: what it works out from the cockpit state, the tap, and
/// that every gallery state draws.
final class LimitsScreenTests: XCTestCase {
    // 2026-12-07 12:28:00 UTC, a Monday (the simulator's clock).
    let now = Date(timeIntervalSince1970: 1_796_646_480)
    let utc = TimeZone(identifier: "UTC")!
    func after(_ hours: Double) -> Double { now.timeIntervalSince1970 + hours * 3600 }

    func state(_ limits: [AgentKind: PlanLimits]) -> CockpitState {
        var state = CockpitState(now: now)
        state.limits = limits
        return state
    }

    func claude(_ five: Double, _ week: Double, fiveLeft: Double = 2.2, age: Double = 30) -> PlanLimits {
        PlanLimits(windows: [
            LimitWindow(name: "five_hour", usedPercent: five, resetsAt: after(fiveLeft), windowMinutes: 300),
            LimitWindow(name: "seven_day", usedPercent: week, resetsAt: after(68.5 + 1.0 / 30), windowMinutes: 10_080),
        ], receivedAt: now.addingTimeInterval(-age))
    }

    func testARowPerAgentAndAGaugePerWindow() throws {
        let codex = PlanLimits(windows: [LimitWindow(name: "primary", usedPercent: 34, resetsAt: after(3.9), windowMinutes: 300)], receivedAt: now)
        let s = LimitsSummary(state([.codex: codex, .claude: claude(23.5, 41.2)]), now: now, timeZone: utc)
        XCTAssertEqual(s.rows.map(\.name), ["CLAUDE", "CODEX"], "Claude Code first")
        XCTAssertNil(s.asOf)
        let five = s.rows[0].gauges[0], week = s.rows[0].gauges[1]
        XCTAssertEqual(five.label, "5 HOURS")
        XCTAssertEqual(five.used, 23.5)
        XCTAssertEqual(five.countdown, "2h 12m")
        XCTAssertEqual(five.resetTime, "14:40")
        XCTAssertEqual(try XCTUnwrap(five.pace), 0.56, accuracy: 0.001)
        XCTAssertFalse(five.aheadOfPace)
        XCTAssertEqual(week.label, "WEEK")
        XCTAssertEqual(week.countdown, "2d 20h")
        XCTAssertEqual(week.resetTime, "THU 09:00", "another day: say which")
        XCTAssertEqual(s.rows[1].gauges.map(\.label), ["5 HOURS"])
        // In another zone the same moment reads differently.
        let amsterdam = LimitsSummary(state([.claude: claude(23.5, 41.2)]), now: now, timeZone: TimeZone(identifier: "Europe/Amsterdam")!)
        XCTAssertEqual(amsterdam.rows[0].gauges.map(\.resetTime), ["15:40", "THU 10:00"])
    }

    func testWarnFromSeventyFiveAndDangerFromNinety() {
        func tone(_ used: Double) -> HUD.Tone {
            LimitsSummary(state([.claude: claude(used, 10)]), now: now, timeZone: utc).rows[0].gauges[0].tone
        }
        XCTAssertEqual(tone(74.9), .accent)
        XCTAssertEqual(tone(75), .warn)
        XCTAssertEqual(tone(89.9), .warn)
        XCTAssertEqual(tone(90), .danger)
        XCTAssertEqual(tone(100), .danger)
        // 92% used with three of five hours to go: ahead of the window.
        let hot = LimitsSummary(state([.claude: claude(92, 10, fiveLeft: 3)]), now: now, timeZone: utc).rows[0].gauges[0]
        XCTAssertTrue(hot.aheadOfPace)
        XCTAssertEqual(hot.shown(left: false), 92)
        XCTAssertEqual(hot.shown(left: true), 8)
        // More than everything is still shown as 100 used, 0 left.
        let over = LimitsSummary(state([.claude: claude(104, 10)]), now: now, timeZone: utc).rows[0].gauges[0]
        XCTAssertEqual(over.shown(left: false), 100)
        XCTAssertEqual(over.shown(left: true), 0)
    }

    func testOldNumbersSayWhenTheyAreFromAndAPassedResetShowsAsReset() {
        let fresh = LimitsSummary(state([.claude: claude(64, 41, age: 9 * 60)]), now: now, timeZone: utc)
        XCTAssertNil(fresh.rows[0].asOf, "nine minutes is not old")
        let old = LimitsSummary(state([.claude: claude(64, 41, fiveLeft: -0.75, age: 3.2 * 3600)]), now: now, timeZone: utc)
        XCTAssertEqual(old.rows[0].asOf, "AS OF 09:16")
        XCTAssertEqual(old.asOf, "AS OF 09:16")
        let five = old.rows[0].gauges[0]
        XCTAssertTrue(five.isReset)
        XCTAssertEqual(five.used, 0)
        XCTAssertEqual(five.countdown, "RESET")
        XCTAssertEqual(five.resetTime, "11:43")
        XCTAssertEqual(five.tone, .dim)
        XCTAssertNil(five.pace)
        XCTAssertEqual(old.rows[0].gauges[1].countdown, "2d 20h", "the week runs on")
        // Yesterday's numbers name the day; last month's the date.
        XCTAssertEqual(LimitsSummary(state([.claude: claude(1, 1, age: 30 * 3600)]), now: now, timeZone: utc).asOf, "AS OF SUN 06:28")
        XCTAssertEqual(LimitsSummary(state([.claude: claude(1, 1, age: 30 * 86_400)]), now: now, timeZone: utc).asOf, "AS OF 7 NOV")
        // The header carries the oldest of several.
        let codex = PlanLimits(windows: [LimitWindow(name: "primary", usedPercent: 3)], receivedAt: now.addingTimeInterval(-3600))
        let both = LimitsSummary(state([.claude: claude(1, 1, age: 2 * 3600), .codex: codex]), now: now, timeZone: utc)
        XCTAssertEqual(both.asOf, "AS OF 10:28")
        XCTAssertEqual(both.rows[1].asOf, "AS OF 11:28")
    }

    func testAWindowWithoutAResetTimeAndTheLastMinute() {
        let bare = PlanLimits(windows: [LimitWindow(name: "primary", usedPercent: 50)], receivedAt: now)
        let g = LimitsSummary(state([.codex: bare]), now: now, timeZone: utc).rows[0].gauges[0]
        XCTAssertNil(g.countdown)
        XCTAssertNil(g.resetTime)
        XCTAssertNil(g.pace)
        XCTAssertEqual(g.label, "PRIMARY")
        XCTAssertEqual(LimitsSummary.countdown(59), "<1m")
        XCTAssertEqual(LimitsSummary.countdown(60), "1m")
        XCTAssertEqual(LimitsSummary.countdown(6 * 86_400 + 23 * 3600 + 59), "6d 23h")
        XCTAssertTrue(LimitsSummary(CockpitState(now: now), now: now, timeZone: utc).rows.isEmpty)
    }

    func testTapSwitchesBetweenUsedAndLeftAndIsRemembered() {
        let store = CockpitStore()
        store.update { $0.limits = [.claude: self.claude(24, 41)] }
        let settings = MemoryPageSettings()
        let screen = LimitsScreen(cockpit: store, settings: settings, timeZone: utc)
        let context = RenderContext(time: 1, date: now)
        XCTAssertFalse(screen.showsLeft)
        XCTAssertTrue(screen.handle(.tap(Point(80, 120)), context))
        XCTAssertTrue(screen.showsLeft)
        // Another screen on the same settings (after a restart) starts there.
        XCTAssertTrue(LimitsScreen(cockpit: store, settings: settings, timeZone: utc).showsLeft)
        XCTAssertTrue(screen.handle(.tap(Point(240, 120)), context))
        XCTAssertFalse(screen.showsLeft)
        XCTAssertFalse(screen.handle(.longPress(Point(80, 120)), context))
        // With nothing to show there is nothing to switch.
        let empty = LimitsScreen(cockpit: CockpitStore(), settings: settings, timeZone: utc)
        XCTAssertFalse(empty.handle(.tap(Point(80, 120)), context))
    }

    func testThePageIsInTheCatalogAndEveryGalleryStateDraws() throws {
        let factory = try XCTUnwrap(ScreenCatalog.factory("limits"))
        XCTAssertEqual(factory.make(ScreenEnvironment.sample()).id, "limits")
        let ids = ScreensGallery.limitsGallery.map(\.id)
        for id in ["limits", "limits-hot", "limits-one", "limits-stale", "limits-empty"] { XCTAssertTrue(ids.contains(id), id) }
        var frames: [String: [UInt32]] = [:]
        for entry in ScreensGallery.limitsGallery {
            let canvas = Canvas(width: Display.width, height: Display.height)
            entry.make().draw(canvas, RenderContext(time: 1, date: now))
            frames[entry.id] = canvas.bitmap.pixels
        }
        // Each state is its own picture.
        XCTAssertEqual(Set(frames.values).count, frames.count)
        // Used and left are different pictures of the same numbers.
        let store = CockpitStore()
        store.update { $0.limits = [.claude: self.claude(24, 41)] }
        func picture(left: Bool) -> [UInt32] {
            let canvas = Canvas(width: Display.width, height: Display.height)
            LimitsScreen(cockpit: store, settings: MemoryPageSettings(left ? [LimitsScreen.leftKey: 1] : [:]), timeZone: utc).draw(canvas, RenderContext(time: 1, date: now))
            return canvas.bitmap.pixels
        }
        XCTAssertNotEqual(picture(left: false), picture(left: true))
    }
}
