import Foundation
import GlanceCockpit
import GlanceCore
import XCTest

@testable import GlanceScreens

// MARK: Clock

final class ExtrasClockTests: XCTestCase {
    // 2026-12-07 12:28:00 UTC, a Monday in ISO week 50.
    let date = Date(timeIntervalSince1970: 1_796_646_480)

    func testFormatsTimeAndDateInTheGivenZone() {
        let utc = ClockModel(timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(utc.hoursMinutes(date), "12:28")
        XCTAssertEqual(utc.seconds(date.addingTimeInterval(7)), "07")
        XCTAssertEqual(utc.dateLine(date), "MONDAY 07 DEC")
        XCTAssertEqual(utc.shortDate(date), "MON 07 DEC")
        XCTAssertEqual(utc.parts(date).week, 50)
        XCTAssertNil(utc.meridiem(date))

        let amsterdam = ClockModel(timeZone: TimeZone(identifier: "Europe/Amsterdam")!)
        XCTAssertEqual(amsterdam.hoursMinutes(date), "13:28")
        XCTAssertEqual(amsterdam.zoneLabel(date), "UTC+1")
        XCTAssertEqual(utc.zoneLabel(date), "UTC")
        XCTAssertEqual(ClockModel(timeZone: TimeZone(identifier: "Asia/Kolkata")!).zoneLabel(date), "UTC+5:30")
        XCTAssertEqual(ClockModel(timeZone: TimeZone(identifier: "America/St_Johns")!).zoneLabel(date), "UTC-3:30")
    }

    func testTwelveHourMode() {
        let m = ClockModel(timeZone: TimeZone(identifier: "UTC")!, use24Hour: false)
        XCTAssertEqual(m.hoursMinutes(date), "12:28")
        XCTAssertEqual(m.meridiem(date), "PM")
        let midnight = Date(timeIntervalSince1970: 1_796_601_600 + 5 * 60)  // 00:05 UTC
        XCTAssertEqual(m.hoursMinutes(midnight), "12:05")
        XCTAssertEqual(m.meridiem(midnight), "AM")
        XCTAssertEqual(m.hoursMinutes(midnight.addingTimeInterval(13 * 3600)), "1:05")
    }

    func testBinaryDigits() {
        let m = ClockModel(timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(m.bcd(date.addingTimeInterval(59)), [1, 2, 2, 8, 5, 9])
        // Every digit fits its column's bit count.
        for (value, bits) in zip(m.bcd(Date(timeIntervalSince1970: 1_796_601_600 + 23 * 3600 + 59 * 60 + 59)), ClockModel.bcdBits) {
            XCTAssertLessThan(value, 1 << bits)
        }
    }

    func testFacesCycleAndAreRemembered() {
        let settings = MemoryPageSettings()
        let clock = ClockScreen(cockpit: nil, settings: settings)
        XCTAssertEqual(clock.face, .digital)
        var seen: [ClockFace] = []
        for _ in 0..<ClockFace.allCases.count {
            XCTAssertTrue(clock.handle(.tap(Point(160, 120)), RenderContext()))
            seen.append(clock.face)
        }
        XCTAssertEqual(seen, [.orbital, .binary, .night, .digital])
        XCTAssertFalse(clock.handle(.swipe(.up, from: Point(0, 0)), RenderContext()))
        clock.cycleFace()
        XCTAssertEqual(settings.integer(ClockScreen.faceKey), ClockFace.orbital.rawValue)
        // A new clock (a restart) comes back on the same face.
        XCTAssertEqual(ClockScreen(cockpit: nil, settings: settings).face, .orbital)
        // Only the orbital face animates faster than once a second.
        XCTAssertEqual(clock.framesPerSecond, 4)
        clock.cycleFace()
        XCTAssertEqual(clock.framesPerSecond, 1)
    }

    func testAgentSummaryLine() {
        let busy = AgentSummary(CockpitStore.sample().state)
        XCTAssertEqual(busy.mood, .needsYou)
        XCTAssertTrue(busy.text.hasPrefix("\(busy.waiting) NEED"), busy.text)
        XCTAssertTrue(busy.text.contains("RUNNING"), busy.text)

        XCTAssertEqual(AgentSummary(CockpitState()).mood, .offline)
        XCTAssertEqual(AgentSummary(CockpitState()).text, "NO AGENT HOSTS")

        var idle = CockpitState()
        idle.hosts = [HostState(id: "h", name: "h", connection: .live)]
        var s = CockpitSession(ref: SessionRef(host: "h", id: "a"), createdAt: Date())
        s.cost = 1.5
        idle.sessions[s.ref] = s
        let summary = AgentSummary(idle)
        XCTAssertEqual(summary.mood, .idle)
        XCTAssertEqual(summary.text, "ALL AGENTS IDLE · $1.50 SPENT")
    }

    func testFormatHelpers() {
        XCTAssertEqual(XFormat.duration(42), "42s")
        XCTAssertEqual(XFormat.duration(7 * 60 + 5), "7m")
        XCTAssertEqual(XFormat.duration(3 * 3600), "3h")
        XCTAssertEqual(XFormat.duration(3 * 3600 + 12 * 60), "3h 12m")
        XCTAssertEqual(XFormat.duration(5 * 86_400 + 4 * 3600 + 9), "5d 4h")
        XCTAssertEqual(XFormat.bytes(512), "512B")
        XCTAssertEqual(XFormat.bytes(3.4 * 1024), "3.4K")
        XCTAssertEqual(XFormat.bytes(32 * 1_073_741_824), "32G")
        XCTAssertEqual(XFormat.countdown(25 * 60), "25:00")
        XCTAssertEqual(XFormat.countdown(59.2), "01:00")
        XCTAssertEqual(XFormat.countdown(90 * 60), "1:30:00")
    }
}

// MARK: Burn

final class ExtrasBurnTests: XCTestCase {
    func testNiceCeiling() {
        XCTAssertEqual(BurnSummary.niceCeiling(0.3), 0.5, accuracy: 1e-9)
        XCTAssertEqual(BurnSummary.niceCeiling(1), 1)
        XCTAssertEqual(BurnSummary.niceCeiling(12.3), 20)
        XCTAssertEqual(BurnSummary.niceCeiling(23.9), 25)
        XCTAssertEqual(BurnSummary.niceCeiling(100), 100)
        XCTAssertEqual(BurnSummary.niceCeiling(101), 200)
        XCTAssertEqual(BurnSummary.niceCeiling(0), 1)
        XCTAssertEqual(BurnSummary.niceCeiling(.nan), 1)
    }

    func testFoldsSubagentsAndRanksSpenders() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = CockpitState(now: now)
        func add(_ id: String, cost: Double, parent: String? = nil, title: String) {
            var s = CockpitSession(ref: SessionRef(host: "h", id: id), createdAt: now)
            s.cost = cost
            s.parentID = parent
            s.title = title
            state.sessions[s.ref] = s
        }
        add("a", cost: 1.0, title: "Alpha")
        add("a1", cost: 2.5, parent: "a", title: "Alpha child")
        add("a2", cost: 0.5, parent: "a1", title: "Grandchild")
        add("b", cost: 3.0, title: "Beta")
        add("c", cost: 0.5, title: "Gamma")
        add("d", cost: 0, title: "Free")
        // $6 an hour for the last ten minutes.
        for minute in 0..<10 { state.costHistory.add(0.1, at: now.addingTimeInterval(-Double(minute) * 60 - 1)) }

        let b = BurnSummary(state)
        XCTAssertEqual(b.total, 7.5, accuracy: 1e-9)
        XCTAssertEqual(b.spenders.map(\.title), ["Alpha", "Beta", "Gamma"])
        XCTAssertEqual(b.spenders[0].cost, 4.0, accuracy: 1e-9)
        XCTAssertEqual(b.spenders[0].share, 4.0 / 7.5, accuracy: 1e-9)
        XCTAssertEqual(b.lastHour, 1.0, accuracy: 1e-9)
        XCTAssertEqual(b.history.count, 60)
        XCTAssertEqual(b.peak, 6.0, accuracy: 1e-9)
        XCTAssertGreaterThan(b.rateNow, 5)
        XCTAssertEqual(b.dayPace, b.rateNow * 24, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(b.gaugeMax, max(b.rateNow, b.peak))
        XCTAssertEqual(BurnSummary(state, top: 1).spenders.count, 1)
    }

    func testSampleCockpitHasNumbers() {
        let b = BurnSummary(CockpitStore.sample().state)
        XCTAssertGreaterThan(b.total, 0)
        XCTAssertGreaterThan(b.rateNow, 0)
        XCTAssertEqual(b.spenders.count, 3)
        XCTAssertTrue(b.spenders.map(\.cost) == b.spenders.map(\.cost).sorted(by: >))
    }
}

// MARK: Life

final class ExtrasLifeTests: XCTestCase {
    func testBlinkerBlockAndGlider() {
        var blinker = LifeGrid([".....", "..#..", "..#..", "..#..", "....."])
        let start = blinker
        let counts = blinker.step()
        XCTAssertEqual(counts.born, 2)
        XCTAssertEqual(counts.died, 2)
        XCTAssertTrue(blinker.isAlive(1, 2) && blinker.isAlive(2, 2) && blinker.isAlive(3, 2))
        XCTAssertFalse(blinker.isAlive(2, 1))
        blinker.step()
        XCTAssertEqual(blinker.shapeHash, start.shapeHash)
        // The centre cell survived both generations and has aged.
        XCTAssertEqual(blinker.age(2, 2), 2)

        var block = LifeGrid(["....", ".##.", ".##.", "...."])
        let before = block.shapeHash
        XCTAssertEqual(block.step().born, 0)
        XCTAssertEqual(block.shapeHash, before)

        // A glider moves one cell diagonally every four generations, and
        // wraps around the torus.
        var glider = LifeGrid(width: 8, height: 8)
        for (x, y) in [(1, 0), (2, 1), (0, 2), (1, 2), (2, 2)] { glider.set(x, y, alive: true) }
        var moved = LifeGrid(width: 8, height: 8)
        for (x, y) in [(1, 0), (2, 1), (0, 2), (1, 2), (2, 2)] { moved.set(x + 1, y + 1, alive: true) }
        for _ in 0..<4 { glider.step() }
        XCTAssertEqual(glider.shapeHash, moved.shapeHash)
        for _ in 0..<(4 * 8 - 4) { glider.step() }
        var home = LifeGrid(width: 8, height: 8)
        for (x, y) in [(1, 0), (2, 1), (0, 2), (1, 2), (2, 2)] { home.set(x, y, alive: true) }
        XCTAssertEqual(glider.shapeHash, home.shapeHash)
        XCTAssertEqual(glider.population, 5)
    }

    func testStagnationDetection() {
        var d = StagnationDetector()
        var block = LifeGrid(["....", ".##.", ".##.", "...."])
        block.step()
        XCTAssertFalse(d.isStagnant(block))
        block.step()
        XCTAssertTrue(d.isStagnant(block), "still life repeats at once")

        d.reset()
        var blinker = LifeGrid([".....", "..#..", "..#..", "..#..", "....."])
        var hits = 0
        for _ in 0..<3 {
            blinker.step()
            if d.isStagnant(blinker) { hits += 1 }
        }
        XCTAssertGreaterThan(hits, 0, "period-2 oscillator")

        var fresh = StagnationDetector()
        XCTAssertTrue(fresh.isStagnant(LifeGrid(width: 4, height: 4)), "extinct")

        // A glider on a big torus never repeats within the window, but its
        // population never changes: flagged after `flatGenerations`.
        d.reset()
        var glider = LifeGrid(width: 64, height: 48)
        for (x, y) in [(1, 0), (2, 1), (0, 2), (1, 2), (2, 2)] { glider.set(x, y, alive: true) }
        var flagged: Int?
        for g in 1...200 {
            glider.step()
            if d.isStagnant(glider) { flagged = g; break }
        }
        XCTAssertEqual(flagged, d.flatGenerations)

        // A fresh soup is lively.
        d.reset()
        let screen = LifeScreen(seed: 7)
        var grid = screen.grid
        for _ in 0..<30 {
            grid.step()
            XCTAssertFalse(d.isStagnant(grid))
        }
    }

    func testTapReseedsAndStagnantBoardsReseedThemselves() {
        let screen = LifeScreen(seed: 1)
        let seeds = screen.seeds
        XCTAssertTrue(screen.handle(.tap(Point(10, 10)), RenderContext()))
        XCTAssertEqual(screen.seeds, seeds + 1)
        XCTAssertFalse(screen.handle(.longPress(Point(10, 10)), RenderContext()))
        // Left alone long enough, every soup settles and is replaced.
        let before = screen.seeds
        screen.warmUp(3000)
        XCTAssertGreaterThan(screen.seeds, before)
    }
}

// MARK: Focus timer

final class ExtrasFocusTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testStartPauseResumeFinishAcknowledge() {
        var timer = FocusTimer(minutes: 25)
        XCTAssertEqual(timer.phase, .ready)
        XCTAssertEqual(timer.remaining(at: t0), 1500)
        timer.tap(at: t0)
        XCTAssertEqual(timer.phase, .running(endsAt: t0.addingTimeInterval(1500)))
        XCTAssertEqual(timer.remaining(at: t0.addingTimeInterval(600)), 900)
        XCTAssertEqual(timer.fractionLeft(at: t0.addingTimeInterval(750)), 0.5, accuracy: 1e-9)

        timer.tap(at: t0.addingTimeInterval(600))
        XCTAssertEqual(timer.phase, .paused(remaining: 900))
        // Paused time does not run.
        XCTAssertEqual(timer.remaining(at: t0.addingTimeInterval(5000)), 900)
        timer.tap(at: t0.addingTimeInterval(5000))
        XCTAssertEqual(timer.phase, .running(endsAt: t0.addingTimeInterval(5900)))

        XCTAssertFalse(timer.update(at: t0.addingTimeInterval(5899)))
        XCTAssertTrue(timer.update(at: t0.addingTimeInterval(5900)))
        XCTAssertEqual(timer.phase, .finished(at: t0.addingTimeInterval(5900)))
        XCTAssertFalse(timer.update(at: t0.addingTimeInterval(6000)), "finishes once")
        XCTAssertEqual(timer.remaining(at: t0.addingTimeInterval(6000)), 0)
        XCTAssertEqual(timer.overtime(at: t0.addingTimeInterval(5983)), 83)

        XCTAssertEqual(timer.completed, 0)
        timer.tap(at: t0.addingTimeInterval(6000))
        XCTAssertEqual(timer.phase, .ready)
        XCTAssertEqual(timer.completed, 1)
    }

    func testTapAfterTheEndFinishesBeforeActing() {
        var timer = FocusTimer(minutes: 5)
        timer.tap(at: t0)
        // Nobody drew a frame in between; a late tap must not "pause" a
        // session that is already over.
        timer.tap(at: t0.addingTimeInterval(400))
        XCTAssertEqual(timer.phase, .ready)
        XCTAssertEqual(timer.completed, 1)
    }

    func testResetAndLengths() {
        var timer = FocusTimer(minutes: 25)
        XCTAssertTrue(timer.adjust(1))
        XCTAssertEqual(timer.minutes, 30)
        XCTAssertTrue(timer.adjust(-2))
        XCTAssertEqual(timer.minutes, 20)
        timer.tap(at: t0)
        XCTAssertFalse(timer.adjust(1), "no length change while running")
        timer.reset()
        XCTAssertEqual(timer.phase, .ready)
        XCTAssertEqual(timer.completed, 0, "a reset session is not counted")
        for _ in 0..<20 { timer.adjust(-1) }
        XCTAssertEqual(timer.minutes, FocusTimer.lengths.first)
        XCTAssertFalse(timer.adjust(-1))
        for _ in 0..<20 { timer.adjust(1) }
        XCTAssertEqual(timer.minutes, FocusTimer.lengths.last)
        XCTAssertEqual(FocusTimer(minutes: 7).minutes, 25, "unknown lengths fall back")
    }

    func testScreenGesturesAndMemory() {
        let settings = MemoryPageSettings()
        let screen = FocusScreen(settings: settings, now: { self.t0 })
        let ctx = RenderContext(time: 0, date: t0)
        XCTAssertTrue(screen.handle(.swipe(.up, from: Point(160, 200)), ctx))
        XCTAssertEqual(settings.integer(FocusScreen.lengthKey), 30)
        XCTAssertTrue(screen.handle(.tap(Point(160, 120)), ctx))
        XCTAssertFalse(screen.handle(.swipe(.down, from: Point(160, 20)), ctx))
        XCTAssertTrue(screen.handle(.longPress(Point(160, 120)), ctx))
        XCTAssertEqual(screen.timer.phase, .ready)

        // Finish one and acknowledge it: today's count is saved.
        _ = screen.handle(.tap(Point(160, 120)), ctx)
        let later = RenderContext(time: 0, date: t0.addingTimeInterval(31 * 60))
        _ = screen.handle(.tap(Point(160, 120)), later)
        XCTAssertEqual(screen.timer.completed, 1)
        XCTAssertEqual(settings.integer(FocusScreen.countKey), 1)
        let reopened = FocusScreen(settings: settings, now: { self.t0.addingTimeInterval(3600) })
        XCTAssertEqual(reopened.timer.minutes, 30)
        XCTAssertEqual(reopened.timer.completed, 1)
        let tomorrow = FocusScreen(settings: settings, now: { self.t0.addingTimeInterval(2 * 86_400) })
        XCTAssertEqual(tomorrow.timer.completed, 0)
    }
}

// MARK: Radar and pulse

final class ExtrasRadarPulseTests: XCTestCase {
    func testRadarGeometry() {
        XCTAssertEqual(RadarContact.range(age: 0), 0)
        XCTAssertEqual(RadarContact.range(age: 3600), 1, accuracy: 1e-9)
        XCTAssertEqual(RadarContact.range(age: 99_999), 1)
        XCTAssertLessThan(RadarContact.range(age: 60), RadarContact.range(age: 600))
        XCTAssertEqual(RadarContact.bearing(for: "abc"), RadarContact.bearing(for: "abc"))
        XCTAssertNotEqual(RadarContact.bearing(for: "abc"), RadarContact.bearing(for: "abd"))

        let state = CockpitStore.sample().state
        let contacts = RadarContact.contacts(state)
        XCTAssertEqual(contacts.count, state.rootSessions.count)
        for c in contacts {
            XCTAssert((0...1).contains(c.range))
            XCTAssert((0..<360).contains(c.bearing))
            if c.status.isActive || c.status == .needsYou { XCTAssertLessThan(c.range, 0.4) }
        }
    }

    func testRadarTapSelects() {
        let screen = RadarScreen(cockpit: CockpitStore.sample())
        let canvas = Canvas(width: Display.width, height: Display.height)
        screen.draw(canvas, RenderContext())
        let first = screen.selected
        XCTAssertNotNil(first)
        // Tapping far from every blip steps to another contact.
        XCTAssertTrue(screen.handle(.tap(Point(300, 230)), RenderContext()))
        XCTAssertNotEqual(screen.selected, first)
    }

    func testHeartbeat() {
        let peak = stride(from: 0.0, to: 1.0, by: 0.001).max { heartbeat(seconds: $0) < heartbeat(seconds: $1) }!
        XCTAssertEqual(peak, 0.172, accuracy: 0.002)
        XCTAssertEqual(heartbeat(seconds: 0.172), 1, accuracy: 0.02)
        XCTAssertEqual(heartbeat(seconds: 0.8), 0, accuracy: 0.001)
        XCTAssertEqual(PulseReading().beatsPerMinute, 0, "flatline with nothing running")
        XCTAssertEqual(PulseReading(running: 1).beatsPerMinute, 48)
        XCTAssertGreaterThan(PulseReading(tokensPerSecond: 50, running: 2).beatsPerMinute, 100)
        XCTAssertEqual(PulseReading(tokensPerSecond: 1e6, running: 2).beatsPerMinute, 180)
        XCTAssertEqual(PulseScreen.netLevel(0), 0)
        XCTAssertEqual(PulseScreen.netLevel(100_000_000), 1, accuracy: 1e-9)
    }
}

// MARK: Catalog

final class ExtrasCatalogTests: XCTestCase {
    func testEveryExtraPageBuildsAndDraws() {
        let env = ScreenEnvironment.sample()
        let ids = ScreenCatalog.extraScreens.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "ids are unique")
        XCTAssertEqual(Set(ids), ["clock", "burn", "vitals", "matrix", "life", "focus", "media", "radar", "pulse", "limits", "pet", "overhead"])
        for id in ScreenCatalog.extraDefaultPages { XCTAssertNotNil(ScreenCatalog.factory(id), id) }
        let saved = ExtrasServices.settings
        ExtrasServices.settings = MemoryPageSettings()
        defer { ExtrasServices.settings = saved }
        for factory in ScreenCatalog.extraScreens {
            let screen = factory.make(env)
            XCTAssertEqual(screen.id, factory.id)
            for theme in Theme.all {
                let canvas = Canvas(width: Display.width, height: Display.height)
                screen.draw(canvas, RenderContext(time: 1.5, theme: theme))
                screen.draw(canvas, RenderContext(time: 2.5, theme: theme))
            }
        }
    }

    func testEveryGalleryEntryRenders() {
        for entry in ScreensGallery.extrasGallery {
            let deck = Deck(screens: [entry.make()])
            let canvas = Canvas(Bitmap(width: Display.width, height: Display.height, fill: .clear))
            deck.render(into: canvas, time: 1)
            // Every pixel painted: nothing left fully transparent.
            XCTAssertFalse(canvas.bitmap.pixels.contains { $0 & 0xFF == 0 }, entry.id)
        }
    }
}
