#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import CoreServices

/// Now Playing reads Spotify and Music with Apple events, which macOS only
/// lets through after the user allowed "Glance > Spotify" (System Settings,
/// Privacy & Security, Automation). This asks macOS for that permission from
/// the app's own process, where the question is certain to be Glance's, and
/// writes what macOS answered to the log. The `osascript` queries of
/// `AppleScriptSource` are children of the app and fall under the same answer.
///
/// A player is only asked about while it runs; nothing here starts one.
enum Automation {
    static let players = [("Spotify", "com.spotify.client"), ("Music", "com.apple.Music")]

    private static let queue = DispatchQueue(label: "glance.automation")
    private nonisolated(unsafe) static var last: [String: OSStatus] = [:]
    private nonisolated(unsafe) static var timer: DispatchSourceTimer?

    /// Checks every few seconds. The first check of a running player may
    /// show the system's question and waits for the answer.
    static func start(log: @escaping @Sendable (String) -> Void) {
        queue.async {
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 2, repeating: 5)
            t.setEventHandler { check(log: log) }
            t.resume()
            timer = t
        }
    }

    private static func check(log: (String) -> Void) {
        for (name, bundleID) in players {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
                last[bundleID] = nil
                continue
            }
            if last[bundleID] == 0 { continue }
            let status = permission(bundleID, ask: true)
            if last[bundleID] != status { log("automation: \(name): \(describe(status))") }
            last[bundleID] = status
        }
    }

    /// What macOS says about Glance sending Apple events to an app:
    /// 0 allowed, -1743 refused, -1744 not asked yet (only with `ask` false),
    /// -600 not running.
    static func permission(_ bundleID: String, ask: Bool) -> OSStatus {
        var target = AEAddressDesc()
        let made = Array(bundleID.utf8).withUnsafeBufferPointer {
            AECreateDesc(typeApplicationBundleID, $0.baseAddress, $0.count, &target)
        }
        guard made == 0 else { return OSStatus(made) }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, ask)
    }

    static func describe(_ status: OSStatus) -> String {
        switch Int(status) {
        case 0: return "allowed"
        case -1743: return "refused (-1743); allow it in System Settings, Privacy & Security, Automation, under Glance"
        case -1744: return "macOS has not asked yet (-1744)"
        case -600: return "not running (-600)"
        default: return "error \(status)"
        }
    }
}
#endif
