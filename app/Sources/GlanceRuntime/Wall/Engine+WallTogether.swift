import Foundation
import GlanceCockpit
import GlanceControl
import GlanceCore
import GlanceProtocol
import GlanceScreens

/// The wall's boards working together (companion detail, a request on a
/// free board, the alert), arranging by touch, wall video, the snapshot,
/// and paced virtual links. Engine-queue confined unless marked public.
extension GlanceEngine {
    /// Boards not touched for this long may be lent out for a request.
    static let wallIdleForPrompt = 15.0

    // MARK: - Companion: a session opens next to the overview

    /// A session was tapped on `origin`'s cockpit overview: open its detail
    /// on the nearest free board instead, so the list stays. False (open it
    /// here, as on a single board) when there is no wall or no free board.
    func wallOpenCompanion(from origin: String, _ ref: SessionRef) -> Bool {
        guard wallState.isActive, wallState.settings?.companion == true, let g = wallState.geometry, g.contains(origin) else { return false }
        let t = time
        let target = g.neighbours(of: origin).first { id in
            guard let c = controllers[id], isWallThere(c, at: t), !isWallPinned(id), cockpitScreen(c) != nil else { return false }
            switch wallState.members[id]?.borrow {
            case nil: return true
            case .companion(let o): return o == origin
            case .prompt: return false
            }
        }
        guard let target, let c = controllers[target], let cockpit = cockpitScreen(c) else { return false }
        if wallState.members[target]?.borrow == nil { lend(c, as: .companion(origin: origin), at: t) }
        c.deck.show("cockpit", at: t)
        guard cockpit.showSession(ref) else {
            giveBack(c, at: t)
            return false
        }
        c.deck.invalidate()
        emit(.boards)
        return true
    }

    // MARK: - Lending boards out

    func isWallPinned(_ id: String) -> Bool { wallState.settings?.pinned.contains(id) ?? false }

    func cockpitScreen(_ c: BoardController) -> CockpitScreen? {
        guard let s = c.screenCache["cockpit"] as? CockpitScreen, c.deck.screens.contains(where: { $0 === s }) else { return nil }
        return s
    }

    func lend(_ c: BoardController, as kind: WallState.Borrow, at t: Double) {
        var m = wallState.members[c.id] ?? WallState.Member()
        if m.borrow == nil { m.previousPage = c.deck.current?.id }
        m.borrow = kind
        m.borrowedAt = t
        wallState.members[c.id] = m
        if wallState.drawing.remove(c.id) != nil { c.deck.invalidate() }
        wallState.sync.drop(c.id)
    }

    /// The board goes back to what it showed before it was lent out.
    func giveBack(_ c: BoardController, at t: Double, restore: Bool = true) {
        guard var m = wallState.members[c.id], m.borrow != nil else { return }
        if restore, let previous = m.previousPage, previous != c.deck.current?.id { c.deck.show(previous, at: t) }
        if restore, let cockpit = cockpitScreen(c), m.previousPage == "cockpit" { cockpit.showOverview() }
        m.borrow = nil
        m.previousPage = nil
        wallState.members[c.id] = m
        c.deck.invalidate()
        emit(.boards)
    }

    /// Ends borrows that are over: a companion whose detail was closed, a
    /// request that was answered. A board the user swiped elsewhere keeps
    /// what they chose.
    func wallBorrows(_ t: Double) {
        for (id, m) in wallState.members {
            guard let kind = m.borrow, let c = controllers[id] else { continue }
            guard isWallThere(c, at: t) else { giveBack(c, at: t, restore: false); continue }
            let page = c.deck.current?.id
            switch kind {
            case .companion(let origin):
                let originThere = controllers[origin].map { isWallThere($0, at: t) } ?? false
                if page != "cockpit" {
                    giveBack(c, at: t, restore: false)
                } else if cockpitScreen(c)?.isShowingOverview == true || !originThere {
                    giveBack(c, at: t)
                }
            case .prompt:
                guard t - m.borrowedAt >= 0.5 else { continue }
                if page == "cockpit", let cockpit = cockpitScreen(c) {
                    guard !cockpit.isAnswering else { continue }
                    // Answered: the next waiting request, else back to what it showed.
                    if cockpitAttention > 0, cockpit.showNextAttention() {
                        wallState.members[id]?.borrowedAt = t
                        c.deck.invalidate()
                    } else {
                        giveBack(c, at: t)
                    }
                } else if page == AgentFeedScreen.screenID {
                    if c.agentPending == 0 { giveBack(c, at: t) }
                } else {
                    giveBack(c, at: t, restore: false)
                }
            }
        }
    }

    // MARK: - A request takes a free board; the wall lights up

    /// Live, or resyncing for a moment after a missed reply (a busy
    /// computer, a hiccup on the line): such a board keeps the job it was
    /// lent for and can take a new one, as `canShowRequests` counts it.
    func isWallThere(_ c: BoardController, at t: Double) -> Bool {
        c.isThere(at: t, grace: options.resyncGrace)
    }

    /// When a new permission request or question arrives: show it on a
    /// free board near where the user last was, and run the alert across
    /// the wall. With no board free just then, the request takes the next
    /// board that frees up while it waits.
    func wallAttention(_ t: Double) {
        let now = cockpitAttention
        let arrived = now > wallState.lastAttention
        wallState.lastAttention = now
        if arrived { wallState.requestWaiting = true }
        if now == 0 { wallState.requestWaiting = false }
        guard wallState.requestWaiting, let s = wallState.settings, let g = wallState.geometry else { return }
        var origin: String?
        // One board at a time shows requests; it shows the next one after.
        let showing = wallState.members.first { $0.value.borrow == .prompt }?.key
        if let showing {
            origin = showing
            wallState.requestWaiting = false
        } else if !s.prompts {
            wallState.requestWaiting = false
        } else if let id = freeBoardForPrompt(t, g), let c = controllers[id], let cockpit = cockpitScreen(c) {
            lend(c, as: .prompt, at: t)
            c.deck.show("cockpit", at: t)
            cockpit.showNewestAttention()
            c.deck.invalidate()
            origin = id
            wallState.requestWaiting = false
            log("wall: request shown on \(c.name)")
            emit(.boards)
        }
        if arrived, s.alert, wallParticipants().count >= 1 {
            let x = origin.flatMap { g.screens[$0]?.midX } ?? g.width / 2
            wallState.alert = WallState.Alert(start: t, originX: x)
        }
    }

    /// A board that is there (`isWallThere`) and that the user is not
    /// using: not touched for 15 s, not pinned, not lent out, with the
    /// cockpit page. Nearest the board touched last; else the last in
    /// reading order (the far end of the wall).
    func freeBoardForPrompt(_ t: Double, _ g: WallGeometry) -> String? {
        let free = g.boards.filter { id in
            guard let c = controllers[id], isWallThere(c, at: t), !isWallPinned(id), cockpitScreen(c) != nil else { return false }
            let m = wallState.members[id]
            return m?.borrow == nil && t - (m?.lastTouch ?? -.infinity) >= GlanceEngine.wallIdleForPrompt
        }
        let touched = wallState.members.filter { $0.value.lastTouch > -.infinity && g.contains($0.key) }
            .max { $0.value.lastTouch < $1.value.lastTouch }?.key
        if let touched { return g.neighbours(of: touched).first(where: free.contains) }
        return free.last
    }

    // MARK: - Arranging and identifying by touch

    /// Draws each board's arrange or identify page. Returns the boards drawn.
    func arrangeTick(_ t: Double, _ date: Date) -> Set<String> {
        let identifying = wallState.arranging == nil
        if let a = wallState.arranging, t - a.lastActivity > 180 {
            log("wall: arranging timed out")
            endArranging()
            return []
        }
        let theme = GlanceConfig.theme(named: config.theme)
        var drawn: Set<String> = []
        let ids: [String]
        if let a = wallState.arranging {
            ids = a.candidates
        } else {
            ids = controllers.values.sorted { $0.order < $1.order }.map(\.id)
        }
        for id in ids {
            guard let c = controllers[id], c.status == .live else { continue }
            let state = arrangeState(for: c, identifying: identifying)
            let entry = wallState.arrangeScreens[id] ?? {
                let screen = ArrangeBoardScreen(state: state)
                let deck = Deck(screens: [screen], theme: theme)
                deck.showsOverlays = false
                return (deck, screen)
            }()
            wallState.arrangeScreens[id] = entry
            if entry.screen.state != state {
                entry.screen.state = state
                entry.deck.invalidate()
            }
            drawn.insert(id)
            guard entry.deck.needsFrame(at: t) else { continue }
            let canvas = Canvas(width: Display.width, height: Display.height)
            entry.deck.render(into: canvas, time: t, date: date)
            c.latestFrame = canvas.bitmap
            c.frameVersion += 1
            publishFrame(c)
        }
        wallState.drawing.subtract(drawn)
        return drawn
    }

    private func arrangeState(for c: BoardController, identifying: Bool) -> ArrangeState {
        let flipped = c.settings.flipped ?? false
        if let a = wallState.arranging {
            let position = a.order.firstIndex(of: c.id).map { $0 + 1 }
            return ArrangeState(name: c.name, position: position, count: a.candidates.count, columns: a.columns, flipped: flipped)
        }
        let g = wallState.geometry
        let position = g?.boards.firstIndex(of: c.id).map { $0 + 1 }
        let columns = g.map(\.layout.columns)
        return ArrangeState(name: c.name, position: position, count: g?.boards.count ?? 1, columns: columns,
                            flipped: flipped, identifying: true)
    }

    /// A touch while arranging or identifying.
    func arrangeTouch(_ c: BoardController, _ event: TouchEvent) {
        guard let entry = wallState.arrangeScreens[c.id] else { return }
        switch event.phase {
        case .down, .move:
            entry.screen.setPressed(event.point)
            entry.deck.invalidate()
            return
        case .up:
            entry.screen.setPressed(nil)
            entry.deck.invalidate()
        }
        guard var a = wallState.arranging else {
            // Identifying: a tap anywhere ends it.
            wallState.identifyUntil = -.infinity
            emit(.boards)
            return
        }
        guard a.candidates.contains(c.id) else { return }
        a.lastActivity = event.time
        switch entry.screen.action(at: event.point) {
        case .flip:
            let flipped = !(c.settings.flipped ?? false)
            wallState.arranging = a
            updateBoard(c.id) { $0.flipped = flipped }
            return
        case .done:
            wallState.arranging = a
            finishArranging()
            return
        case .pick:
            if let i = a.order.firstIndex(of: c.id) {
                // Tapping again undoes it (and every board tapped after it).
                a.order.removeSubrange(i...)
            } else {
                a.order.append(c.id)
            }
        }
        wallState.arranging = a
        emit(.boards)
        if a.order.count == a.candidates.count { finishArranging() }
    }

    /// Saves the order tapped as the wall and shows the alignment card.
    func finishArranging() {
        guard let a = wallState.arranging else { return }
        guard a.order.count >= 2 else {
            log("wall: fewer than two boards tapped; wall unchanged")
            endArranging()
            return
        }
        let cols = a.columns ?? a.order.count
        var rows: [[String?]] = stride(from: 0, to: a.order.count, by: cols).map { start in
            Array(a.order[start..<min(a.order.count, start + cols)]).map { Optional($0) }
        }
        if let last = rows.indices.last, rows.count > 1, rows[last].count < cols {
            rows[last] += Array(repeating: nil, count: cols - rows[last].count)
        }
        var s = a.base ?? WallSettings(rows: rows)
        s.rows = rows
        s.pinned = s.pinned.filter(a.order.contains)
        endArranging()
        setWallLocked(s)
        log("wall: \(a.order.compactMap { controllers[$0]?.name }.joined(separator: ", "))")
        wallState.showAlign = true
        rebuildWallDeck()
        _ = showWallPageLocked(WallAlignScreen.pageID, at: time)
    }

    func endArranging() {
        wallState.arranging = nil
        wallState.arrangeScreens = [:]
        for c in controllers.values { c.deck.invalidate() }
        wallState.deck.invalidate()
        emit(.boards)
    }

    // MARK: - Video across the wall

    /// Shows a video frame across the wall (on the wall video page).
    /// Returns the status, or nil without a wall.
    public func showWallVideoFrame(_ frame: Bitmap, focus: Bool = true) -> WallVideoStatus? {
        sync {
            guard wallState.isActive else { return nil }
            if wallState.video == nil {
                wallState.video = WallVideoScreen()
                rebuildWallDeck()
            }
            wallState.video?.show(frame)
            if focus, wallState.deck.current?.id != WallVideoScreen.pageID {
                if wallState.deck.current?.id != WallVideoScreen.pageID { wallState.videoReturn = wallState.deck.current?.id }
                wallState.deck.show(WallVideoScreen.pageID)
                emit(.boards)
            }
            wallState.deck.invalidate()
            return wallVideoStatusLocked()
        }
    }

    /// The wall video status: whether it shows, its size, the frames the
    /// slowest link can carry.
    public func wallVideoStatus() -> WallVideoStatus? { sync { wallState.isActive ? wallVideoStatusLocked() : nil } }

    /// Stops wall video: the wall goes back to what it showed.
    public func stopWallVideo() {
        queue.async { [self] in
            guard let video = wallState.video else { return }
            video.stop()
            let back = wallState.videoReturn
            wallState.video = nil
            wallState.videoReturn = nil
            wallState.screenCache[WallVideoScreen.pageID] = nil
            rebuildWallDeck()
            if let back { wallState.deck.show(back) }
            emit(.boards)
        }
    }

    private func wallVideoStatusLocked() -> WallVideoStatus {
        let g = wallState.geometry
        let fps = wallParticipants().compactMap { controllers[$0]?.link?.session.capacityFPS }.min()
        return WallVideoStatus(visible: wallState.deck.current?.id == WallVideoScreen.pageID && wallParticipants().count >= 2,
                               width: g?.width ?? 0, height: g?.height ?? 0, linkFPS: fps, frames: wallState.video?.frames ?? 0)
    }

    /// Whether touches on this board belong to the wall now (arranging,
    /// identifying, or a member of a wall): API taps then take the same path
    /// as a finger's.
    func wallTakesTouches(_ id: String) -> Bool {
        sync {
            if let a = wallState.arranging { return a.candidates.contains(id) }
            if time < wallState.identifyUntil { return true }
            return wallState.settings?.boardIDs.contains(id) ?? false
        }
    }

    /// The wall draws this board's frame now (its own deck must not).
    func wallOwnsFrame(_ id: String) -> Bool {
        wallState.drawing.contains(id) || wallState.arrangeScreens[id] != nil
    }

    // MARK: - Snapshot

    func wallSnapshotLocked() -> WallSnapshot? {
        guard let s = wallState.settings, let g = wallState.geometry else { return nil }
        let spanning = wallState.deck.current.map { $0.id != WallSettings.split } ?? false
        let participants = Set(wallParticipants())
        let boards = g.boards.map { id -> WallSnapshot.Board in
            let c = controllers[id]
            let status = c?.status ?? .unplugged
            var role = "own"
            if wallState.arranging != nil { role = "arranging" }
            else if isWallPinned(id) { role = "pinned" }
            else if status != .live { role = "missing" }
            else if let b = wallState.members[id]?.borrow {
                if case .companion = b { role = "companion" } else { role = "prompt" }
            } else if spanning && participants.count >= 2 { role = "wall" }
            let slot = g.slot(id)
            let outline = g.outlines[id] ?? (0, 0)
            return WallSnapshot.Board(id: id, name: c?.name ?? "Board \(id.suffix(4).uppercased())", column: slot?.column ?? 0,
                                      row: slot?.row ?? 0, flipped: slot?.flipped ?? false, pinned: isWallPinned(id), status: status,
                                      role: role, page: role == "wall" ? wallState.deck.current?.id : c?.deck.current?.id,
                                      rect: g.screens[id] ?? Rect(0, 0, 0, 0), outlineX: outline.x, outlineY: outline.y)
        }
        let order = g.boards
        let gapX = order.count > 1 ? zip(order, order.dropFirst()).lazy.compactMap { g.gap(from: $0, to: $1) }.first : nil
        let below = order.first.flatMap { a in order.first { g.slot($0)?.column == g.slot(a)?.column && g.slot($0)?.row == 1 }.flatMap { g.gap(from: a, to: $0) } }
        let mode = wallState.arranging != nil ? "arranging" : time < wallState.identifyUntil ? "identifying" : spanning && participants.count >= 2 ? "span" : "split"
        return WallSnapshot(settings: s, width: g.width, height: g.height, columns: g.layout.columns, rows: g.layout.rows,
                            boards: boards, mode: mode, page: wallState.deck.current?.id ?? WallSettings.split,
                            pages: wallState.deck.screens.map(\.id), gapX: gapX, gapY: below, sync: wallState.sync.stats,
                            arrangeOrder: wallState.arranging?.order, arrangeBoards: wallState.arranging?.candidates)
    }

    // MARK: - Paced virtual links

    /// A virtual board's transport, slowed to a serial line's speed when
    /// `Options.virtualLineRate` or `GLANCE_VIRTUAL_BAUD` (a rate, or a comma
    /// list in board order) asks for it. Otherwise the transport as is.
    func virtualTransport(_ inner: ByteTransport, id: String) -> ByteTransport {
        var rate = options.virtualLineRate?(id)
        if rate == nil, let env = ProcessInfo.processInfo.environment["GLANCE_VIRTUAL_BAUD"] {
            let list = env.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            let order = controllers[id]?.order ?? 0
            let index = controllers.values.filter { $0.isVirtual && $0.order < order }.count
            rate = list.isEmpty ? nil : list[min(index, list.count - 1)]
        }
        guard let rate, rate > 0 else { return inner }
        return PacedTransport(inner, bitsPerSecond: Double(rate))
    }
}

/// Wall video status for the control API and `glancectl play`.
public struct WallVideoStatus: Equatable, Sendable {
    public var visible: Bool
    public var width: Int
    public var height: Int
    public var linkFPS: Double?
    public var frames: Int
}
