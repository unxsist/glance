import Foundation

/// Who the pet is. The name and unit number come from a hash of the
/// computer's host name, so the same computer always has the same pet and
/// nothing about the computer itself is shown. The level comes from the
/// tokens the agents have produced since it moved in.
public struct PetIdentity: Equatable, Sendable {
    /// One word, uppercase: `GASKET`.
    public var name: String
    /// Four hex digits: `3F9A`.
    public var unit: String

    public init(name: String, unit: String) {
        self.name = name
        self.unit = unit
    }

    /// Workshop parts, none of them a known character's name.
    static let names = [
        "GASKET", "SHIM", "DOWEL", "CALIPER", "FERRULE", "FETTLE", "BEZEL", "COTTER",
        "TAPPET", "SOLDER", "PINION", "SPANNER", "LATCH", "CLEVIS", "BUSHING", "DETENT",
        "KNURL", "FLANGE", "TRUNNION", "GIMBAL", "PIVOT", "CHAMFER", "SHACKLE", "TOGGLE",
        "DIODE", "RELAY", "MANDREL", "COLLET", "SPINDLE", "TENON", "DOVETAIL", "SCRIBE",
    ]

    /// The pet of the computer called `host`. Case and a trailing `.local`
    /// (or any domain) do not matter, so a network change does not swap it.
    public static func derive(host: String) -> PetIdentity {
        let short = host.lowercased().split(separator: ".").first.map(String.init) ?? ""
        let hash = fnv1a(short.isEmpty ? "glance" : short)
        return PetIdentity(name: names[Int(hash % UInt64(names.count))], unit: String(format: "%04X", (hash >> 20) & 0xFFFF))
    }

    /// FNV-1a, the stable hash the radar and the portraits use.
    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    // MARK: Levels

    /// Tokens for the first step. Each level costs one step more than the
    /// one before, so early levels come within a day and later ones take
    /// real work.
    public static let levelStep = 100_000

    /// Tokens needed to reach `level` (level 1 is where it starts).
    public static func threshold(level: Int) -> Int {
        let n = max(0, level - 1)
        return levelStep * n * (n + 1) / 2
    }

    /// The level reached with `tokens` fed.
    public static func level(tokens: Int) -> Int {
        var level = 1
        while threshold(level: level + 1) <= max(0, tokens) { level += 1 }
        return level
    }

    /// How far `tokens` is from its level towards the next, 0..<1.
    public static func progress(tokens: Int) -> Double {
        let level = level(tokens: tokens)
        let from = threshold(level: level), to = threshold(level: level + 1)
        return Double(max(0, tokens) - from) / Double(to - from)
    }
}
