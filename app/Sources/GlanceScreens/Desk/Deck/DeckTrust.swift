import Foundation
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Keys from the deck file that run code (commands, HTTP, typing, apps)
/// must be approved once, on the board, before they run or poll. The
/// approval is the key's whole `fingerprint` (label, action, hold action,
/// state command), so whoever edits the file later, a person or an agent,
/// cannot quietly turn a key you already trust into something else: the
/// next press shows exactly what changed and asks again.
///
/// Approvals are kept outside the config folder, in
/// `$XDG_STATE_HOME/glance/deck-approved.json` (`~/.local/state/glance/`),
/// so a process that can write the deck file does not also get to approve
/// it by writing a second file next to it.
public final class DeckApprovals: @unchecked Sendable {
    public let file: URL?
    private let lock = NSLock()
    private var approved: Set<String>
    private var loadedAt: Date?

    /// `file` nil keeps approvals in memory only (tests, the simulator).
    public init(file: URL?, approved: Set<String> = []) {
        self.file = file
        self.approved = approved
        if let file, let data = try? Data(contentsOf: file),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = o["approved"] as? [String] {
            self.approved.formUnion(list)
        }
    }

    public static var defaultFile: URL {
        let env = ProcessInfo.processInfo.environment
        #if os(Windows)
        return WindowsFolders.state(env).appendingPathComponent("deck-approved.json")
        #else
        let base = env["XDG_STATE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state")
        return base.appendingPathComponent("glance/deck-approved.json")
        #endif
    }

    public func isApproved(_ key: DeckKey) -> Bool {
        !key.needsApproval || lock.locked { approved.contains(key.fingerprint) }
    }

    public func approve(_ key: DeckKey) {
        let list: [String] = lock.locked {
            approved.insert(key.fingerprint)
            return approved.sorted()
        }
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["approved": list], options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: file, options: .atomic)
            #if !os(Windows)
            _ = chmod(file.path, 0o600)
            #endif
        }
    }
}

/// Checks on the deck file itself, as ssh checks its config: a file that
/// someone else owns, or that others may write, does not get to run
/// anything (its media, page and deck keys still work).
public enum DeckFileTrust {
    /// Why the file must not run commands, or nil when it is fine.
    public static func problem(with file: URL) -> String? {
        #if os(Windows)
        // The owner and access list stand in for uid and mode bits; the
        // folder counts too, since whoever may write it can replace the file.
        if let why = Win32.othersMayWrite(file.path) { return "deck file is \(why)" }
        if let why = Win32.othersMayWrite(file.deletingLastPathComponent().path) { return "deck folder is \(why)" }
        return nil
        #else
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        if info.st_uid != getuid() { return "deck file is owned by another user" }
        if info.st_mode & 0o022 != 0 { return "deck file is writable by others (chmod go-w)" }
        // The folder too: whoever can write it can replace the file.
        var dir = stat()
        if stat(file.deletingLastPathComponent().path, &dir) == 0 {
            if dir.st_uid != getuid() && dir.st_uid != 0 { return "deck folder is owned by another user" }
            if dir.st_mode & 0o022 != 0 && dir.st_mode & 0o1000 == 0 { return "deck folder is writable by others" }
        }
        return nil
        #endif
    }
}
