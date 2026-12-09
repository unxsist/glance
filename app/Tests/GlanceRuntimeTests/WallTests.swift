import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens
import XCTest

@testable import GlanceRuntime

/// Step-keeping on its own: a clock, two links of different speed.
final class WallSyncTests: XCTestCase {
    /// Runs `frames` wall frames over boards with these latencies (seconds
    /// from hand-over to ACK). Returns the stats.
    func simulate(_ latency: [String: Double], frames: Int, aligned: Bool) -> WallSync.Stats {
        var sync = WallSync()
        var t = 0.0
        for _ in 0..<frames {
            XCTAssertTrue(sync.ready(at: t))
            let holds = sync.begin(at: t, boards: latency.keys.sorted(), aligned: aligned)
            var acks: [(String, Double)] = []
            for (id, l) in latency {
                let released = t + (holds[id] ?? 0)
                sync.released(id, at: released, changed: true)
                acks.append((id, released + l))
            }
            // Until every board acknowledged, the next frame must wait.
            XCTAssertFalse(sync.ready(at: t + 0.001))
            for (id, at) in acks.sorted(by: { $0.1 < $1.1 }) { sync.acknowledged(id, at: at) }
            t = acks.map(\.1).max()! + 0.001
            XCTAssertTrue(sync.ready(at: t))
        }
        _ = sync.begin(at: t, boards: [], aligned: aligned)
        return sync.stats
    }

    func testBarrierKeepsBoardsWithinOneFrame() {
        let s = simulate(["fast": 0.010, "slow": 0.060], frames: 40, aligned: false)
        XCTAssertEqual(s.frames, 40)
        XCTAssertLessThanOrEqual(s.framesApart, 1)
        XCTAssertEqual(s.stragglers, 0)
        // The fast board finishes 50 ms before the slow one, every frame.
        XCTAssertEqual(s.skewMedian, 50, accuracy: 1)
        // The wall runs at the slow link's pace.
        XCTAssertEqual(s.framesPerSecond, 1 / 0.061, accuracy: 1)
        XCTAssertEqual(s.latency["slow"] ?? 0, 60, accuracy: 1)
    }

    func testAlignedHoldsTheFastBoardBack() {
        let s = simulate(["fast": 0.010, "slow": 0.060], frames: 40, aligned: true)
        XCTAssertLessThanOrEqual(s.framesApart, 1)
        // After the first frame has measured the links, both finish together.
        XCTAssertLessThan(s.skewMedian, 1)
        XCTAssertGreaterThanOrEqual(s.skewMax, 49, "the first frame, before anything was measured")
    }

    func testAStragglerIsLeftBehindAfterTheTimeout() {
        var sync = WallSync()
        _ = sync.begin(at: 0, boards: ["a", "b"], aligned: false)
        sync.released("a", at: 0, changed: true)
        sync.released("b", at: 0, changed: true)
        sync.acknowledged("a", at: 0.02)
        XCTAssertFalse(sync.ready(at: 0.5))
        XCTAssertEqual(sync.waitingFor, ["b"])
        XCTAssertTrue(sync.ready(at: 1.0))
        _ = sync.begin(at: 1.0, boards: ["a", "b"], aligned: false)
        XCTAssertEqual(sync.stats.stragglers, 1)
        // A board whose part did not change has nothing to draw: not waited for.
        sync.released("a", at: 1.0, changed: false)
        sync.released("b", at: 1.0, changed: true)
        XCTAssertEqual(sync.waitingFor, ["b"])
        // Nor one whose link found nothing to send.
        sync.markDrawn("b")
        XCTAssertTrue(sync.ready(at: 1.01))
        // A board that leaves is not waited for.
        _ = sync.begin(at: 1.1, boards: ["a", "b"], aligned: false)
        sync.drop("b")
        sync.released("a", at: 1.1, changed: true)
        sync.acknowledged("a", at: 1.12)
        XCTAssertTrue(sync.ready(at: 1.13))
    }
}

/// The wall's settings in the config file.
final class WallSettingsTests: XCTestCase {
    func testJSONRoundTrip() throws {
        var s = WallSettings(rows: [["a", "b"], ["c", nil]])
        s.spacingX = 1.5
        s.spacingY = -0.5
        s.pages = ["split", "wall-clock"]
        s.pinned = ["c"]
        s.companion = false
        s.alert = false
        s.sync = .barrier
        s.extra["future"] = .string("kept")
        let text = s.json.serialized()
        let back = try XCTUnwrap(WallSettings(json: try GlanceControl.JSONValue.parse(text)))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.boardIDs, ["a", "b", "c"])
        XCTAssertEqual(back.layout(flipped: ["b"]).slots.first { $0.board == "b" }?.flipped, true)
        XCTAssertNil(WallSettings(json: .object(["spacing": .number(1)])), "rows are required")
    }

    func testTheConfigKeepsTheWall() throws {
        var config = GlanceConfig()
        XCTAssertNil(config.wall)
        config.wall = WallSettings(row: ["a", "b", "c"])
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try config.write(to: url)
        let loaded = try GlanceConfig.load(from: url)
        XCTAssertEqual(loaded.wall, WallSettings(row: ["a", "b", "c"]))
        XCTAssertEqual(loaded.wall?.pageIDs, WallSettings.defaultPages)
        config.wall = nil
        XCTAssertNil(config.wall)
    }
}

/// The wall in the engine, on virtual boards.
final class WallEngineTests: XCTestCase {
    var dir: URL!
    var engine: GlanceEngine?

    override func setUp() { dir = temporaryDirectory() }

    override func tearDown() {
        engine?.stop()
        engine = nil
        try? FileManager.default.removeItem(at: dir)
    }

    func start(_ options: GlanceEngine.Options) -> GlanceEngine {
        let e = GlanceEngine(options: options)
        e.start()
        engine = e
        return e
    }

    /// `count` live virtual boards made into a wall in a row.
    func wall(_ count: Int, cockpit: CockpitStore = CockpitStore(), sync: WallSettings.Sync = .barrier,
              options: ((inout GlanceEngine.Options) -> Void)? = nil) -> (GlanceEngine, [String]) {
        var o = testOptions(dir, cockpit: cockpit)
        options?(&o)
        let e = start(o)
        let names = ["Left", "Middle", "Right", "Fourth"]
        let ids = (0..<count).map { e.addVirtualBoard(name: names[$0]) }
        XCTAssertTrue(eventually { ids.allSatisfy { e.board($0)?.status == .live } })
        var s = WallSettings(row: ids)
        s.sync = sync
        e.setWall(s)
        XCTAssertTrue(eventually { e.wall != nil })
        return (e, ids)
    }

    /// These depend on the engine's real-time pacing (link timings, idle
    /// times, the alert's 1.6 s). On the 3-core macOS CI runner they fail
    /// at random places (a board briefly \"missing\", a slow link that is
    /// not slower); they run on Linux CI and on a Mac outside CI.
    func skipOnTheMacRunner() throws {
        #if os(macOS)
        if ProcessInfo.processInfo.environment["CI"] != nil { throw XCTSkip("timing-sensitive; unreliable on the macOS CI runner") }
        #endif
    }

    func role(_ e: GlanceEngine, _ id: String) -> String? { e.wall?.boards.first { $0.id == id }?.role }

    func testASpanningPageIsRenderedOnceAndCutPerBoard() throws {
        let (e, ids) = wall(3)
        XCTAssertEqual(e.wall?.width, 1277)
        XCTAssertEqual(e.wall?.mode, "split")
        XCTAssertTrue(e.showWallPage("wall-clock"))
        XCTAssertTrue(eventually { e.wall?.mode == "span" && ids.allSatisfy { self.role(e, $0) == "wall" } })
        Thread.sleep(forTimeInterval: 0.5)
        // Each board's frame is its part of the one wall picture.
        let (picture, parts, geometry) = e.sync { (e.wallState.frame, ids.map { e.controllers[$0]?.latestFrame }, e.wallState.geometry) }
        let g = try XCTUnwrap(geometry), wall = try XCTUnwrap(picture)
        XCTAssertEqual(wall.width, g.width)
        for (id, part) in zip(ids, parts) {
            XCTAssertEqual(part?.pixels, g.cut(wall, for: id)?.pixels, "\(id)'s frame is its cut of the wall")
        }
        // And that is what each panel shows.
        for id in ids {
            let vb = try XCTUnwrap(e.virtualBoard(id))
            XCTAssertTrue(eventually { e.sync { e.controllers[id]?.latestFrame?.rgb565 } == vb.framebuffer }, "panel \(id)")
        }
        // The wall picture puts them side by side.
        let shot = try XCTUnwrap(e.wallPicture())
        XCTAssertEqual(shot.width, g.width + 16)
        XCTAssertTrue(e.showWallPage(WallSettings.split))
        XCTAssertTrue(eventually { e.wall?.mode == "split" })
        XCTAssertFalse(e.showWallPage("no-such-page"))
    }

    func testASlowLinkKeepsTheWallInStep() throws {
        try skipOnTheMacRunner()
        // The first board at the base line rate, the others at 2 Mbaud.
        let made = Locked(0)
        let (e, ids) = wall(3, sync: .barrier) { o in
            o.virtualLineRate = { _ in
                var n = 0
                made.mutate { $0 += 1; n = $0 }
                return n == 1 ? 921_600 : 2_000_000
            }
        }
        // Rain falls on every board, so every link has work each frame.
        XCTAssertTrue(e.showWallPage("wall-matrix"))
        Thread.sleep(forTimeInterval: 4)
        let s = try XCTUnwrap(e.wall?.sync)
        XCTAssertGreaterThan(s.frames, 5)
        XCTAssertLessThanOrEqual(s.framesApart, 1, "no board ever more than one wall frame ahead")
        // How long each link takes, and how the two modes compare, are
        // measurements: on a shared CI runner the CPU, not the modelled line
        // rate, decides them. There only the invariants above are checked.
        let timingIsMeaningful = ProcessInfo.processInfo.environment["CI"] == nil
        let slow = s.latency[ids[0]] ?? 0, fast = s.latency[ids[1]] ?? 0
        if timingIsMeaningful { XCTAssertGreaterThan(slow, fast, "the slow link takes longer: \(s.latency)") }

        // Aligned: the fast boards are handed their parts later, by how much
        // sooner they finish, so all finish together.
        e.updateWall { $0.sync = .aligned }
        Thread.sleep(forTimeInterval: 4)
        let a = try XCTUnwrap(e.wall?.sync)
        XCTAssertLessThanOrEqual(a.framesApart, 1)
        XCTAssertGreaterThan(a.frames, 5)
        if timingIsMeaningful { XCTAssertLessThan(a.skewMedian, s.skewMedian, "aligned \(a.skewMedian) ms, barrier \(s.skewMedian) ms") }
        print("wall sync, aligned: \(a)")
        print("wall sync, barrier, one link at 921600, two at 2M: \(s) ids \(ids) rates \(ids.map { id in e.sync { (e.controllers[id]?.link?.transport as? PacedTransport)?.bitsPerSecond } as Any }) cap \(ids.map { e.board($0)?.link.capacityFPS as Any })")
    }

    func testSwipesMoveTheWholeWall() throws {
        let (e, ids) = wall(3)
        let pages = try XCTUnwrap(e.wall?.pages)
        XCTAssertEqual(pages.first, WallSettings.split)
        // In split mode, a swipe past a board's last page moves the wall on.
        let last = try XCTUnwrap(e.board(ids[1])?.pages.last?.id)
        XCTAssertTrue(e.showPage(ids[1], page: last))
        Thread.sleep(forTimeInterval: 0.3)
        e.swipe(ids[1], .left)
        XCTAssertTrue(eventually { e.wall?.page == pages[1] }, "page \(String(describing: e.wall?.page))")
        Thread.sleep(forTimeInterval: 0.4)
        // On a spanning page, a swipe on any board is a swipe on the wall.
        e.swipe(ids[2], .left)
        XCTAssertTrue(eventually { e.wall?.page == pages[2] })
        Thread.sleep(forTimeInterval: 0.4)
        e.swipe(ids[0], .right)
        XCTAssertTrue(eventually { e.wall?.page == pages[1] })
        // Past the last wall page it goes round.
        XCTAssertTrue(e.showWallPage(pages.last!))
        Thread.sleep(forTimeInterval: 0.4)
        e.swipe(ids[0], .left)
        XCTAssertTrue(eventually { e.wall?.page == pages[0] })
    }

    func testTouchesLandOnTheWallPageInWallCoordinates() throws {
        let (e, ids) = wall(2)
        XCTAssertTrue(e.showWallPage(WallAlignScreen.pageID))
        XCTAssertTrue(eventually { e.wall?.mode == "span" })
        Thread.sleep(forTimeInterval: 0.4)
        // The align card's "+" key sits on the first board; DONE on the last.
        let before = try XCTUnwrap(e.wall?.settings.spacingX)
        // A tap on the first board's "+" (74...134, 190...234 on that board).
        e.tap(ids[0], at: Point(104, 212))
        XCTAssertTrue(eventually { (e.wall?.settings.spacingX ?? 0) > before }, "spacing \(String(describing: e.wall?.settings.spacingX))")
    }

    func testDegradesWhenBoardsLeaveAndRecovers() throws {
        let (e, ids) = wall(2)
        XCTAssertTrue(e.showWallPage("wall-clock"))
        XCTAssertTrue(eventually { e.wall?.mode == "span" })
        // Pinning one leaves a single board: each shows its own pages.
        e.updateWall { $0.pinned = [ids[1]] }
        XCTAssertTrue(eventually { e.wall?.mode == "split" })
        XCTAssertEqual(role(e, ids[1]), "pinned")
        // Back to two: the wall page returns.
        e.updateWall { $0.pinned = [] }
        XCTAssertTrue(eventually { e.wall?.mode == "span" && e.wall?.page == "wall-clock" })
        // An unplugged board is missing; the other carries on alone.
        e.sync { e.controllers[ids[1]]?.link?.session.close() }
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "missing" && e.wall?.mode == "split" })
        // The wall shows split and remembers the page to come back to.
        XCTAssertTrue(eventually { e.wall?.page == WallSettings.split && e.sync { e.wallState.resumePage } == "wall-clock" })
        // The left board draws its own pages again.
        XCTAssertTrue(eventually { e.sync { e.wallState.drawing.isEmpty } })
    }

    func testThreeBoardsLoseOneAndLayTheirPagesOutOverTwo() throws {
        let (e, ids) = wall(3)
        XCTAssertTrue(e.showWallPage("wall-clock"))
        XCTAssertTrue(eventually { e.wall?.mode == "span" })
        e.updateWall { $0.pinned = [ids[1]] }
        XCTAssertTrue(eventually { e.sync { e.wallState.active?.boards } == [ids[0], ids[2]] && e.wall?.mode == "span" })
        XCTAssertEqual(role(e, ids[1]), "pinned")
        // The pinned board renders its own deck again.
        XCTAssertTrue(eventually { e.sync { !e.wallState.drawing.contains(ids[1]) } })
    }

    func testCompanionOpensTheSessionNextToTheList() throws {
        try skipOnTheMacRunner()
        let store = CockpitStore.sample()
        let (e, ids) = wall(2, cockpit: store)
        let ref = try XCTUnwrap(store.state.sessions.keys.sorted { $0.description < $1.description }.first)
        Thread.sleep(forTimeInterval: 0.2)
        let cockpit = try XCTUnwrap(e.sync { e.controllers[ids[0]]?.screenCache["cockpit"] as? CockpitScreen })
        XCTAssertTrue(e.showPage(ids[0], page: "cockpit"))
        let opened = try XCTUnwrap(e.sync { cockpit.openSessionElsewhere?(ref) })
        XCTAssertTrue(opened)
        // (A board resyncing just then shows as missing until it is back.)
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "companion" }, "role \(String(describing: role(e, ids[1])))")
        XCTAssertEqual(e.board(ids[1])?.page, "cockpit")
        let other = try XCTUnwrap(e.sync { e.controllers[ids[1]]?.screenCache["cockpit"] as? CockpitScreen })
        XCTAssertEqual(e.sync { other.shownSession }, ref)
        XCTAssertTrue(e.sync { cockpit.isShowingOverview }, "the list stays on the first board")
        // Closing the detail gives the board back.
        e.sync { other.showOverview() }
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "own" })

        // A pinned neighbour is never lent out: the session opens in place.
        e.updateWall { $0.pinned = [ids[1]] }
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "pinned" })
        XCTAssertEqual(e.sync { cockpit.openSessionElsewhere?(ref) }, false)

        // Without a wall, a board behaves as it always did.
        e.setWall(nil)
        XCTAssertTrue(eventually { e.wall == nil })
        XCTAssertTrue(eventually { e.sync { cockpit.openSessionElsewhere == nil } })
    }

    func askPermission(_ e: GlanceEngine, session: String) throws {
        let body = """
            {"agent": "claude", "session": "\(session)", "event": "permission", "wait": true, "timeout": 60,
             "directory": "/tmp/proj", "permission": {"action": "bash", "detail": "rm -rf build"}}
            """
        _ = e.agents.report(try AgentReport.decode(Data(body.utf8)))
    }

    func testARequestTakesAFreeBoardNearTheUser() throws {
        try skipOnTheMacRunner()
        let store = CockpitStore()
        let (e, ids) = wall(3, cockpit: store)
        XCTAssertTrue(e.showWallPage("wall-clock"))
        XCTAssertTrue(eventually { e.wall?.mode == "span" })
        // The user was just at the right-hand board.
        e.tap(ids[2], at: Point(5, 120))
        XCTAssertTrue(eventually { e.sync { (e.wallState.members[ids[2]]?.lastTouch ?? -.infinity) > -.infinity } })
        try askPermission(e, session: "s1")
        // The wall lights up (briefly: checked first, a slow machine may take longer than the sweep).
        XCTAssertTrue(eventually { e.sync { e.wallState.alert != nil } })
        // It shows on the board next to where they were, not under their hand.
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "prompt" }, "roles \(String(describing: e.wall?.boards.map(\.role)))")
        XCTAssertEqual(e.board(ids[1])?.page, "cockpit")
        let cockpit = try XCTUnwrap(e.sync { e.controllers[ids[1]]?.screenCache["cockpit"] as? CockpitScreen })
        XCTAssertTrue(e.sync { cockpit.isAnswering })
        // The wall carries on over the other two, and lights up. (On a busy
        // machine one of them may be resyncing just then: the wall shows
        // split until it is back.)
        XCTAssertTrue(eventually { e.wall?.mode == "span" && e.sync { e.wallState.active?.boards } == [ids[0], ids[2]] },
                      "\(String(describing: e.wall?.mode)) \(String(describing: e.sync { e.wallState.active?.boards }))")
        // Answered: the board goes back to the wall.
        let permission = try XCTUnwrap(store.state.pendingPermissions.first)
        let done = expectation(description: "answered")
        Task {
            try? await store.reply(to: permission, .once)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "wall" }, "role \(String(describing: self.role(e, ids[1])))")
    }

    func testRequestsSkipPinnedBoardsAndNeedAWall() throws {
        try skipOnTheMacRunner()
        let store = CockpitStore()
        let (e, ids) = wall(3, cockpit: store)
        e.updateWall { $0.pinned = [ids[2]] }
        XCTAssertTrue(eventually { self.role(e, ids[2]) == "pinned" })
        try askPermission(e, session: "s2")
        // Nobody touched anything: the far end of the wall that is free.
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "prompt" }, "roles \(String(describing: e.wall?.boards.map(\.role)))")
        XCTAssertEqual(e.board(ids[2])?.page, e.board(ids[2])?.pages.first?.id, "the pinned board stays put")

        // No wall: the request waits on the marker, no page changes.
        let (single, _) = (e, ids)
        single.setWall(nil)
        XCTAssertTrue(eventually { single.wall == nil })
        for id in ids { _ = single.showPage(id, page: "clock") }
        try askPermission(single, session: "s3")
        Thread.sleep(forTimeInterval: 0.5)
        for id in ids { XCTAssertEqual(single.board(id)?.page, "clock") }
    }

    func testARequestWaitsForABoardToFreeUp() throws {
        try skipOnTheMacRunner()
        let store = CockpitStore()
        let (e, ids) = wall(2, cockpit: store)
        e.updateWall { $0.pinned = [ids[1]] }
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "pinned" })
        // The user is at the one board that is not pinned: no board is free.
        e.tap(ids[0], at: Point(5, 120))
        XCTAssertTrue(eventually { e.sync { (e.wallState.members[ids[0]]?.lastTouch ?? -.infinity) > -.infinity } })
        try askPermission(e, session: "s5")
        XCTAssertTrue(eventually { e.sync { e.cockpitAttention } == 1 })
        XCTAssertTrue(eventually { e.sync { e.wallState.lastAttention } == 1 })
        XCTAssertTrue(e.sync { e.wallState.members.values.allSatisfy { $0.borrow == nil } }, "no board took it")
        // A board frees up while the request waits: it shows there.
        e.updateWall { $0.pinned = [] }
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "prompt" }, "roles \(String(describing: e.wall?.boards.map(\.role)))")
    }

    func testALentBoardKeepsItsJobThroughAResync() throws {
        try skipOnTheMacRunner()
        let store = CockpitStore()
        let (e, ids) = wall(2, cockpit: store)
        try askPermission(e, session: "s6")
        XCTAssertTrue(eventually { self.role(e, ids[1]) == "prompt" }, "roles \(String(describing: e.wall?.boards.map(\.role)))")
        // The line to that board carries nothing for a moment, as after a
        // lost frame: the session starts over.
        let transport = try XCTUnwrap(e.sync { e.controllers[ids[1]]?.link?.transport as? VirtualBoardTransport })
        e.sync {
            e.controllers[ids[1]]?.link?.session.timing.silenceTimeout = 0.2
            transport.faults.maxWorkingBaud = 0
        }
        XCTAssertTrue(eventually { e.board(ids[1])?.status == .connecting })
        Thread.sleep(forTimeInterval: 0.3)
        e.sync {
            transport.faults.maxWorkingBaud = nil
            e.controllers[ids[1]]?.link?.session.timing.silenceTimeout = 5
        }
        // Back, it still shows the request.
        XCTAssertTrue(eventually { e.board(ids[1])?.status == .live && self.role(e, ids[1]) == "prompt" }, "role \(String(describing: role(e, ids[1])))")
        XCTAssertTrue(e.sync { e.controllers[ids[1]].flatMap { e.cockpitScreen($0) }?.isAnswering ?? false })
    }

    func testArrangingByTapping() throws {
        let (e, ids) = wall(3)
        e.setWall(nil)
        XCTAssertTrue(eventually { e.wall == nil })
        e.arrangeWall()
        XCTAssertTrue(eventually { e.sync { e.wallState.arranging != nil } })
        Thread.sleep(forTimeInterval: 0.2)
        // The right-hand board was upside down: FLIP, then the order.
        e.tap(ids[0], at: Point(ArrangeBoardScreen.flipRect.midX, ArrangeBoardScreen.flipRect.midY))
        XCTAssertTrue(eventually { e.board(ids[0])?.settings.flipped == true })
        for id in [ids[2], ids[1]] {
            e.tap(id, at: Point(160, 100))
            Thread.sleep(forTimeInterval: 0.15)
        }
        // A second tap undoes the last one.
        e.tap(ids[1], at: Point(160, 100))
        XCTAssertTrue(eventually { e.sync { e.wallState.arranging?.order } == [ids[2]] })
        e.tap(ids[1], at: Point(160, 100))
        Thread.sleep(forTimeInterval: 0.15)
        e.tap(ids[0], at: Point(160, 100))
        XCTAssertTrue(eventually { e.wall?.settings.rows == [[ids[2], ids[1], ids[0]]] }, "rows \(String(describing: e.wall?.settings.rows))")
        XCTAssertEqual(e.wall?.page, WallAlignScreen.pageID)
        XCTAssertEqual(e.wall?.boards.last?.flipped, true)
        // Kept in the config.
        e.saveNow()
        let saved = try GlanceConfig.load(from: dir.appendingPathComponent("config.json"))
        XCTAssertEqual(saved.wall?.boardIDs, [ids[2], ids[1], ids[0]])
    }

    func testTheWallComesBackFromTheConfig() throws {
        let (e, ids) = wall(2)
        e.updateWall { $0.spacingX = 2.5 }
        XCTAssertTrue(eventually { e.wall?.settings.spacingX == 2.5 })
        e.saveNow()
        e.stop()
        engine = nil
        let again = start(testOptions(dir))
        XCTAssertTrue(eventually { again.wall?.settings.boardIDs == ids })
        XCTAssertEqual(again.wall?.settings.spacingX, 2.5)
    }
}
