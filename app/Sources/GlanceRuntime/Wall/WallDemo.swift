import Foundation

extension GlanceEngine {
    /// Line rate the demo's virtual boards are paced at, so the wall shows
    /// the real links' limits (a serial line at 921600 baud, the rate every
    /// board starts at; boards that switch to 2 Mbaud do better).
    public static let demoLineRate = 921_600

    /// `glanced demo --wall`: the virtual boards as one wall (a row of up
    /// to three, two rows from four on), showing the wall clock. A wall
    /// already made of these boards is kept as it is.
    public func makeDemoWall() {
        let ids = boards.filter { $0.kind == .virtual }.map(\.id)
        guard ids.count >= 2 else { return }
        if let current = wall?.settings, Set(current.boardIDs) == Set(ids) { return }
        let columns = ids.count <= 3 ? ids.count : (ids.count + 1) / 2
        let rows: [[String?]] = stride(from: 0, to: ids.count, by: columns).map { start in
            let row = ids[start..<min(ids.count, start + columns)].map { Optional($0) }
            return row + Array(repeating: nil, count: columns - row.count)
        }
        setWall(WallSettings(rows: rows))
        queue.async { [self] in _ = showWallPageLocked("wall-clock", at: time) }
    }
}
