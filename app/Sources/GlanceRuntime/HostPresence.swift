import Foundation
import GlanceScreens
#if os(Windows)
import CGlanceWin
#endif

/// Whether somebody is at the computer, as far as the computer says.
public enum HostPresence: String, Sendable {
    /// In use, or unknown: a board is never dimmed on a guess.
    case active
    /// No input for a while (what counts as a while is the desktop's rule on
    /// Linux, `HostPresenceProbe.macIdleSeconds` on macOS and Windows).
    case idle
    /// The screen is locked.
    case locked
}

/// Asks the host whether its screen is locked or its session idle, for
/// boards with `awayDim`. Linux asks logind; macOS reads the IO registry.
/// Both run a small program through the desk's command runner, so nothing
/// here needs a display connection or a framework. Windows answers
/// in-process: the session's lock state and the time since the last input.
public enum HostPresenceProbe {
    /// No input for this long counts as idle on macOS and Windows.
    public static let macIdleSeconds = 600.0

    // MARK: Windows

    /// Locked says more than idle; Windows not saying is `active`.
    static func windows(locked: Int, idleSeconds: Double) -> HostPresence {
        if locked == 1 { return .locked }
        return idleSeconds >= macIdleSeconds ? .idle : .active
    }

    // MARK: Linux

    /// `loginctl show-session <id> -p LockedHint -p IdleHint`. The session
    /// is this process's own when it has one, else the user's display
    /// session (`auto`), which is what a background service needs.
    static func loginctl(environment: [String: String]) -> HostCommand {
        let own = environment["XDG_SESSION_ID"].flatMap { $0.isEmpty ? nil : $0 }
        return HostCommand("loginctl", ["show-session", own ?? "auto", "-p", "LockedHint", "-p", "IdleHint"])
    }

    /// Reads `LockedHint=yes` / `IdleHint=no` lines. Nil when neither is
    /// there (not a logind answer).
    static func parseLoginctl(_ output: String) -> HostPresence? {
        var hints: [String: Bool] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            hints[parts[0]] = parts[1] == "yes"
        }
        guard hints["LockedHint"] != nil || hints["IdleHint"] != nil else { return nil }
        if hints["LockedHint"] == true { return .locked }
        return hints["IdleHint"] == true ? .idle : .active
    }

    // MARK: macOS (from Apple's key names)

    /// The registry root carries the console's lock state.
    static let ioregLock = HostCommand("/usr/sbin/ioreg", ["-n", "Root", "-d1"])
    /// The HID system carries the time since the last input.
    static let ioregIdle = HostCommand("/usr/sbin/ioreg", ["-c", "IOHIDSystem", "-d", "4"])

    /// `"CGSSessionScreenIsLocked"=Yes` in the console users, or
    /// `"IOConsoleLocked" = Yes`.
    static func parseIoregLocked(_ output: String) -> Bool {
        let squeezed = output.replacingOccurrences(of: " ", with: "")
        return squeezed.contains("\"CGSSessionScreenIsLocked\"=Yes") || squeezed.contains("\"IOConsoleLocked\"=Yes")
    }

    /// Seconds since the last input, from `"HIDIdleTime" = <nanoseconds>`.
    static func parseIoregIdleSeconds(_ output: String) -> Double? {
        guard let key = output.range(of: "\"HIDIdleTime\"") else { return nil }
        let digits = output[key.upperBound...].drop { $0 == " " || $0 == "=" }.prefix { $0.isNumber }
        return Double(digits).map { $0 / 1_000_000_000 }
    }

    // MARK: Reading

    /// What the host says now; `.active` when it says nothing usable.
    public static func read(runner: HostRunner, mac: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) async -> HostPresence {
        if mac {
            let lock = await runner.run(ioregLock, timeout: 3)
            if lock.succeeded, parseIoregLocked(lock.output) { return .locked }
            let idle = await runner.run(ioregIdle, timeout: 3)
            if idle.succeeded, let seconds = parseIoregIdleSeconds(idle.output), seconds >= macIdleSeconds { return .idle }
            return .active
        }
        let result = await runner.run(loginctl(environment: environment), timeout: 3)
        guard result.succeeded else { return .active }
        return parseLoginctl(result.output) ?? .active
    }

    /// The probe for this computer.
    public static func system(runner: HostRunner = DeskServices.shared.runner) -> @Sendable () async -> HostPresence {
        #if os(Windows)
        return { windows(locked: Int(glance_session_locked()), idleSeconds: Double(glance_idle_milliseconds()) / 1000) }
        #else
        #if os(macOS)
        let mac = true
        #else
        let mac = false
        #endif
        return { await read(runner: runner, mac: mac) }
        #endif
    }
}

extension GlanceEngine {
    /// Asks the host whether somebody is there, when a board cares and the
    /// last answer is a few seconds old. Called every second from
    /// housekeeping; the answer comes back on the engine queue.
    func probePresence() {
        guard controllers.values.contains(where: { $0.settings.awayDim }) else {
            // Nobody asks any more: forget an old "locked".
            if hostPresence != .active { presenceChanged(.active) }
            return
        }
        let t = time
        guard !presenceProbing, t - lastPresenceProbe >= options.presenceInterval else { return }
        presenceProbing = true
        lastPresenceProbe = t
        let probe = options.presenceProbe ?? HostPresenceProbe.system()
        Task.detached { [weak self] in
            let presence = await probe()
            guard let self else { return }
            self.queue.async {
                self.presenceProbing = false
                if self.running, presence != self.hostPresence { self.presenceChanged(presence) }
            }
        }
    }

    private func presenceChanged(_ presence: HostPresence) {
        hostPresence = presence
        log("host \(presence.rawValue)")
        for c in controllers.values { updateBacklight(c) }
    }
}
