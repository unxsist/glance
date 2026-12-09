import Foundation
import GlanceCore
import GlanceScreens

/// A short sound from the computer when an agent needs you or is done
/// (`GlanceConfig.chime`). The sounds are assets (`Assets/sounds`, made by
/// `scripts/build-sounds.py`), played by the system's own player.
enum Chime: String, CaseIterable {
    case needsYou = "needs-you"
    case done

    /// At most one sound in this many seconds: five agents finishing
    /// together are one chime, not a carillon.
    static let minimumGap = 10.0

    /// The sound file, when the assets folder has it.
    func file(assets: URL? = Assets.shared.root) -> URL? {
        guard let url = assets?.appendingPathComponent("sounds/\(rawValue).wav"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Which sound these events are worth, by what is turned on. Needing
    /// you matters more than being done when both happen at once.
    static func sound(for events: Set<SessionSignals.Event>, settings: ChimeSettings) -> Chime? {
        if settings.needsYou, events.contains(.needsYou) { return .needsYou }
        if settings.done, events.contains(.done) { return .done }
        return nil
    }

    /// The command that plays `file` here: `afplay` on macOS; on Windows
    /// the engine's own `desk-input play` (`windowsHelper`, Windows' own
    /// player in a short process); on Linux the first of `pw-play`,
    /// `paplay` and `aplay` that is installed. Nil when there is no player.
    static func player(for file: URL, mac: Bool, windowsHelper: String? = nil, find: (String) -> String? = { HostSearchPath.find($0) }) -> HostCommand? {
        if mac { return HostCommand("/usr/bin/afplay", [file.path]) }
        if let windowsHelper { return HostCommand(windowsHelper, ["desk-input", "play", file.path]) }
        for (program, arguments) in [("pw-play", []), ("paplay", []), ("aplay", ["-q"])] {
            if let path = find(program) { return HostCommand(path, arguments + [file.path]) }
        }
        return nil
    }
}

extension GlanceEngine {
    /// Plays the sound these events are worth, unless chimes are off, it is
    /// night, or one played a moment ago.
    func chime(_ events: Set<SessionSignals.Event>) {
        guard let sound = Chime.sound(for: events, settings: config.chime) else { return }
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        guard !config.night.contains(minute: (comps.hour ?? 12) * 60 + (comps.minute ?? 0)) else { return }
        let t = time
        guard t - lastChimeAt >= Chime.minimumGap else { return }
        #if os(macOS)
        let mac = true
        #else
        let mac = false
        #endif
        #if os(Windows)
        let helper: String? = WindowsDeskPlatform.ownExecutable()
        #else
        let helper: String? = nil
        #endif
        let find = options.chimeFinder ?? { HostSearchPath.find($0) }
        guard let file = sound.file(), let command = Chime.player(for: file, mac: mac, windowsHelper: helper, find: find) else {
            if !chimeComplained {
                chimeComplained = true
                log("chime: no sound file or no player (pw-play, paplay, aplay; afplay on macOS)")
            }
            return
        }
        lastChimeAt = t
        let runner = options.chimeRunner ?? DeskServices.shared.runner
        let log = options.log
        Task.detached {
            let result = await runner.run(command, timeout: 5)
            if !result.succeeded { log?("chime: \(command.executable): \(result.failureReason)") }
        }
    }
}
