import Foundation
import GlanceControl
import GlanceCore

/// A wall: several boards that act as one installation. Kept in the config
/// file under `wall` (see docs/wall.md):
///
///     "wall": {
///       "rows": [["240ac4aaaaaa", "240ac4bbbbbb", "240ac4cccccc"]],
///       "spacing": { "x": 0, "y": 0 },
///       "pages": ["split", "wall-clock", "wall-pulse", "wall-matrix", "wall-media"],
///       "pinned": ["240ac4cccccc"],
///       "together": { "companion": true, "prompts": true, "alert": true },
///       "sync": "aligned"
///     }
///
/// Which way up each board is comes from the board's own `flipped` setting.
public struct WallSettings: Equatable, Sendable {
    /// How keeping the boards in step works.
    public enum Sync: String, Sendable, CaseIterable {
        /// Every board shows wall frame N before any is given N+1.
        case barrier
        /// As `barrier`, and boards with a faster link get their part a
        /// little later, so all of them finish drawing at the same moment.
        case aligned
    }

    /// Board ids by row, top first, left to right; nil (JSON null or "")
    /// for an empty place.
    public var rows: [[String?]]
    /// Millimetres between neighbouring boards' edges (0: touching).
    public var spacingX = 0.0
    public var spacingY = 0.0
    /// Wall pages in order; `split` is "every board its own pages".
    /// Nil: `WallSettings.defaultPages`.
    public var pages: [String]?
    /// Boards that keep their own pages whatever the wall does (a key deck
    /// you always want at hand). Spanning pages flow around them.
    public var pinned: [String] = []
    /// Open a tapped session's detail on the neighbouring board.
    public var companion = true
    /// Show a new permission request or question on a free board.
    public var prompts = true
    /// Sweep the whole wall when an agent starts waiting for you.
    public var alert = true
    public var sync = Sync.aligned
    /// Fields this version does not know.
    public var extra: [String: JSONValue] = [:]

    public static let split = "split"
    public static let defaultPages = [split, "wall-clock", "wall-pulse", "wall-matrix", "wall-media"]

    public init(rows: [[String?]]) { self.rows = rows }

    /// One row of boards, left to right.
    public init(row: [String]) { self.rows = [row.map { Optional($0) }] }

    public var boardIDs: [String] { rows.flatMap { $0.compactMap { $0 } } }

    public var pageIDs: [String] {
        var seen = Set<String>()
        return (pages ?? WallSettings.defaultPages).filter { seen.insert($0).inserted }
    }

    public func layout(flipped: Set<String>) -> WallLayout {
        WallLayout(rows: rows, flipped: flipped, spacingX: spacingX, spacingY: spacingY)
    }

    public init?(json: JSONValue) {
        guard var o = json.object else { return nil }
        func take(_ key: String) -> JSONValue? { o.removeValue(forKey: key) }
        guard let r = take("rows")?.array else { return nil }
        rows = r.map { ($0.array ?? []).map { $0.string.flatMap { $0.isEmpty ? nil : $0 } } }
        if let s = take("spacing") {
            if let x = s["x"]?.double { spacingX = x }
            if let y = s["y"]?.double { spacingY = y }
        }
        if let p = take("pages")?.array { pages = p.compactMap(\.string) }
        if let p = take("pinned")?.array { pinned = p.compactMap(\.string) }
        if let t = take("together") {
            if let v = t["companion"]?.bool { companion = v }
            if let v = t["prompts"]?.bool { prompts = v }
            if let v = t["alert"]?.bool { alert = v }
        }
        if let s = take("sync")?.string, let v = Sync(rawValue: s) { sync = v }
        extra = o
    }

    public var json: JSONValue {
        var o = extra
        o["rows"] = .array(rows.map { .array($0.map { $0.map(JSONValue.string) ?? .null }) })
        o["spacing"] = .object(["x": .number(spacingX), "y": .number(spacingY)])
        if let pages { o["pages"] = .array(pages.map { .string($0) }) }
        if !pinned.isEmpty { o["pinned"] = .array(pinned.map { .string($0) }) }
        o["together"] = .object(["companion": .bool(companion), "prompts": .bool(prompts), "alert": .bool(alert)])
        o["sync"] = .string(sync.rawValue)
        return .object(o)
    }
}

extension GlanceConfig {
    /// The wall, if boards are arranged into one. Stored under `wall`.
    public var wall: WallSettings? {
        get { extra["wall"].flatMap(WallSettings.init(json:)) }
        set { extra["wall"] = newValue?.json }
    }
}
