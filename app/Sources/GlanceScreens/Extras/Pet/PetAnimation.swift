import Foundation

/// A small painted mark near the pet: a heart, a snore, a knock burst.
public struct PetEffect: Equatable, Sendable {
    /// Asset name: `pet-fx-heart`, or an icon of the set (`icon-sparkle-16`).
    public var art: String
    /// Centre of the mark, relative to the point between the pet's boots
    /// (x to the right, y up).
    public var x: Int
    public var y: Int
    /// 0...1.
    public var opacity: Double
}

/// One frame of the pet: which painted pose, where, and what goes with it.
public struct PetPose: Equatable, Sendable {
    /// Sprite name without the `pet-` prefix: `idle`, `knock-2`.
    public var sprite: String
    /// Offset from its resting place, in pixels (dy negative is up).
    public var dx = 0
    public var dy = 0
    public var effects: [PetEffect] = []
    /// The glass lights up for this frame (a knock lands).
    public var flash = false
}

/// The pet's movement. Every pose is a painted sprite; the code only says
/// which one shows when, and moves it by a few pixels.
///
/// Time is quantised to eighths of a second (the page draws at 8 frames a
/// second). Frames in which nothing moves cost nothing on the link, so what
/// matters is how often the picture changes, and each state is written to
/// change only as often as it needs: a blink every few seconds when idle,
/// a tapping finger when busy, bursts with long rests when it wants you.
public enum PetAnimation {
    /// Frames per second while a state shows.
    public static func rate(_ state: PetState) -> Int { state == .sleep ? 2 : 8 }

    /// Every sprite the timelines use (and so every one that must be painted).
    public static let sprites = [
        "idle", "look-left", "look-right", "blink", "work-1", "work-2", "multi-1", "multi-2",
        "stare", "tap-1", "tap-2", "knock-1", "knock-2", "wave-1", "wave-2", "point",
        "crouch", "jump", "dizzy-1", "dizzy-2", "facepalm", "salute", "sleep-1", "sleep-2",
    ]

    /// The effect marks painted for the pet.
    public static let effects = ["heart", "snore", "burst", "spiral"]

    struct Key {
        var sprite: String
        var hold: Double
        var dy = 0
        var flash = false

        init(_ sprite: String, _ hold: Double, dy: Int = 0, flash: Bool = false) {
            self.sprite = sprite
            self.hold = hold
            self.dy = dy
            self.flash = flash
        }
    }

    /// The key showing at `t`. A loop wraps; a one-shot holds its last key.
    static func key(_ keys: [Key], at t: Double, loops: Bool = true) -> (key: Key, index: Int, into: Double) {
        let total = keys.reduce(0) { $0 + $1.hold }
        var at = max(0, t)
        if loops { at = at.truncatingRemainder(dividingBy: total) } else if at >= total { return (keys[keys.count - 1], keys.count - 1, at - total) }
        // Half a frame of slack so a time that sits on a boundary (0.375
        // after float sums) lands in the key that starts there.
        at += 1.0 / 32
        for (i, key) in keys.enumerated() {
            if at < key.hold { return (key, i, at) }
            at -= key.hold
        }
        return (keys[keys.count - 1], keys.count - 1, 0)
    }

    // MARK: Timelines

    static let idle: [Key] = [
        Key("idle", 2.5), Key("blink", 0.125), Key("idle", 2.0), Key("look-left", 1.25), Key("idle", 0.5),
        Key("look-right", 1.25), Key("idle", 2.0), Key("blink", 0.125), Key("idle", 0.125), Key("blink", 0.125), Key("idle", 2.0),
    ]

    /// One agent: an unhurried, uneven tapping on the slate.
    static let work: [Key] = [
        Key("work-1", 0.375), Key("work-2", 0.125), Key("work-1", 0.25), Key("work-2", 0.125), Key("work-1", 0.25), Key("work-2", 0.125),
        Key("work-1", 0.75), Key("work-2", 0.125), Key("work-1", 0.25), Key("work-2", 0.125), Key("work-1", 0.5),
    ]

    /// Two agents: the same slate, twice as fast.
    static let workFast: [Key] = [
        Key("work-1", 0.125), Key("work-2", 0.125), Key("work-1", 0.125), Key("work-2", 0.125), Key("work-1", 0.125), Key("work-2", 0.125),
        Key("work-1", 0.25), Key("work-2", 0.125), Key("work-1", 0.125), Key("work-2", 0.125), Key("work-1", 0.375),
    ]

    /// Three or more: back and forth between three floating panels.
    static let multi: [Key] = [
        Key("multi-1", 0.5), Key("multi-2", 0.5), Key("multi-1", 0.375), Key("multi-2", 0.375), Key("multi-1", 0.25), Key("multi-2", 0.5),
    ]

    /// Needs you, at first: a stare, an impatient tap on the wrist, and a
    /// pointer at the line of text below.
    static let stare: [Key] = [
        Key("stare", 1.5), Key("tap-1", 0.25), Key("tap-2", 0.125), Key("tap-1", 0.125), Key("tap-2", 0.125), Key("tap-1", 0.125),
        Key("tap-2", 0.125), Key("tap-1", 0.25), Key("stare", 1.0), Key("point", 1.25),
    ]

    static let knocks: [Key] = [
        Key("knock-1", 0.25), Key("knock-2", 0.125, flash: true), Key("knock-1", 0.125), Key("knock-2", 0.125, flash: true),
        Key("knock-1", 0.125), Key("knock-2", 0.25, flash: true),
    ]

    /// After thirty seconds: three knocks on the glass, then a rest.
    static let knock: [Key] = knocks + [Key("stare", 1.5), Key("point", 1.5), Key("stare", 2.0)]

    /// After two minutes: two seconds of waving, three knocks, a rest.
    static let wave: [Key] = [
        Key("wave-1", 0.25), Key("wave-2", 0.25), Key("wave-1", 0.25), Key("wave-2", 0.25),
        Key("wave-1", 0.25), Key("wave-2", 0.25), Key("wave-1", 0.25), Key("wave-2", 0.25),
    ] + knocks + [Key("point", 2.0), Key("stare", 2.0)]

    /// A finished run: two jumps, a salute, then at ease. The top of each
    /// jump is held for two frames: it reads as hang time, and it is one
    /// repaint of the whole sprite fewer.
    static let celebrate: [Key] = [
        Key("crouch", 0.25), Key("jump", 0.125, dy: -9), Key("jump", 0.25, dy: -15), Key("jump", 0.125, dy: -9),
        Key("crouch", 0.125), Key("idle", 0.375),
        Key("crouch", 0.25), Key("jump", 0.125, dy: -9), Key("jump", 0.25, dy: -15), Key("jump", 0.125, dy: -9),
        Key("crouch", 0.125), Key("salute", 2.5), Key("idle", 1.0),
    ]

    /// A failed run: it reels, then the hand goes to the visor.
    static let reel: [Key] = [
        Key("dizzy-1", 0.375), Key("dizzy-2", 0.375), Key("dizzy-1", 0.375), Key("dizzy-2", 0.375),
        Key("dizzy-1", 0.375), Key("dizzy-2", 0.375), Key("dizzy-1", 0.375), Key("dizzy-2", 0.375), Key("facepalm", 1.0),
    ]

    /// A session that retries: a slow sway for as long as it lasts.
    static let sway: [Key] = [Key("dizzy-1", 0.625), Key("dizzy-2", 0.625)]

    static let thanks: [Key] = [Key("salute", 0.125, dy: -3), Key("salute", 0.125, dy: -1), Key("salute", 1.0)]

    static let sleep: [Key] = [Key("sleep-1", 3.0), Key("sleep-2", 3.0)]

    // MARK: Poses

    /// The pose `t` seconds into `state`.
    public static func pose(_ state: PetState, intensity: Int = 0, at t: Double) -> PetPose {
        switch state {
        case .idle:
            return PetPose(sprite: key(idle, at: t).key.sprite)

        case .busy:
            let keys = intensity >= 2 ? multi : (intensity == 1 ? workFast : work)
            return PetPose(sprite: key(keys, at: t).key.sprite)

        case .attention:
            let k = key(intensity >= 2 ? wave : (intensity == 1 ? knock : stare), at: t).key
            var pose = PetPose(sprite: k.sprite, flash: k.flash)
            // The burst sits on the fist, which is at the glass.
            if k.flash { pose.effects = [PetEffect(art: "pet-fx-burst-16", x: fist.x, y: fist.y, opacity: 1)] }
            return pose

        case .celebrate:
            let k = key(celebrate, at: t, loops: false)
            var pose = PetPose(sprite: k.key.sprite, dy: k.key.dy)
            // A spark on each side at the top of each jump.
            if k.key.sprite == "jump", k.key.dy <= -13 {
                pose.effects = [
                    PetEffect(art: "icon-sparkle-16", x: -42, y: 104, opacity: 1), PetEffect(art: "icon-sparkle-16", x: 42, y: 90, opacity: 1),
                ]
            }
            return pose

        case .dizzy:
            let k = intensity >= 1 ? key(reel, at: t, loops: false) : key(sway, at: t)
            var pose = PetPose(sprite: k.key.sprite)
            if k.key.sprite != "facepalm" {
                // The spiral circles over the helmet, a step with each sway.
                // (the helmet leans left in one frame and right in the other).
                let lean = k.key.sprite == "dizzy-1" ? -14 : 13
                let orbit = [(-6, 0), (5, 2), (6, 0), (-5, 2)][k.index % 4]
                pose.effects = [PetEffect(art: "pet-fx-spiral-16", x: lean + orbit.0, y: 103 + orbit.1, opacity: 1)]
            }
            return pose

        case .heart:
            let k = key(thanks, at: t, loops: false).key
            var pose = PetPose(sprite: k.sprite, dy: k.dy)
            // The heart rises a pixel a frame and thins out at the end. It
            // stops beside the helmet: higher up, the "Allowed" notice that
            // follows an answer would cover it.
            let step = Int((max(0, t) * 8).rounded(.down))
            if step < 16 {
                pose.effects = [PetEffect(art: "pet-fx-heart-16", x: 36, y: 80 + min(step, 12), opacity: step < 12 ? 1 : Double(16 - step) / 5)]
            }
            return pose

        case .sleep:
            let k = key(sleep, at: t)
            var pose = PetPose(sprite: k.key.sprite)
            // A snore drifts up on every breath out, in four steps.
            if k.index == 1 {
                let step = Int(k.into / 0.5)
                if step < 4 {
                    pose.effects = [PetEffect(art: "pet-fx-snore-16", x: 24 + 5 * step, y: 76 + 7 * step, opacity: [1, 1, 0.7, 0.4][step])]
                }
            }
            return pose
        }
    }

    /// Where the fist meets the glass in `knock-2`, from the boots.
    static let fist = (x: -27, y: 66)

    /// The frames between two states, an eighth of a second each: how the
    /// pet gets from what it did to what it does now. Empty when the new
    /// state's own first frames are the reaction.
    public static func entrance(from: PetState, to: PetState, intensity: Int = 0) -> [PetPose] {
        guard from != to else { return [] }
        // Waking up: on its feet with the visor still dark, then the lights.
        if from == .sleep, to != .attention {
            return [PetPose(sprite: "blink", dy: 2), PetPose(sprite: "blink")]
        }
        switch to {
        case .sleep:
            // Sits down.
            return [PetPose(sprite: "crouch"), PetPose(sprite: "sleep-1", dy: -2)]
        case .attention:
            // Snaps round to face you, with a start and a mark over its head.
            let mark = [PetEffect(art: "icon-needs-you-16", x: 34, y: 104, opacity: 1)]
            return [-4, -2, 0, 0].map { PetPose(sprite: "stare", dy: $0, effects: mark) }
        case .celebrate, .heart:
            return []
        case .idle, .busy, .dizzy:
            // Lands in its new pose: down two, up one, still.
            var first = pose(to, intensity: intensity, at: 0)
            var second = first
            first.dy += 2
            second.dy -= 1
            return [first, second]
        }
    }

    /// The pose `t` seconds after the pet went from `from` to `to`: the
    /// entrance first, then the state's own timeline from its start.
    public static func pose(from: PetState?, to: PetState, intensity: Int = 0, at t: Double) -> PetPose {
        guard let from else { return pose(to, intensity: intensity, at: t) }
        let frames = entrance(from: from, to: to, intensity: intensity)
        let frame = Int((max(0, t) * 8 + 0.25).rounded(.down))
        if frame < frames.count { return frames[frame] }
        return pose(to, intensity: intensity, at: t - Double(frames.count) / 8)
    }
}
