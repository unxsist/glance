import Foundation
import GlanceCockpit
import GlanceControl

/// What a studio client (the browser studio, the desktop app) needs to list
/// requests that wait for the user and to answer a permission without a
/// board: the `waiting` entries of the state and the `permission` command.
extension Studio {
    /// `text` as a client must show it: every control, format (zero-width,
    /// bidi override), separator, private-use and unassigned character other
    /// than the newline becomes `?`, the rule the board's permission pane
    /// uses, so nothing can hide or reorder what the user approves.
    static func visible(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                out.append("?")
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Whether a client shows this request exactly as it is. A request that
    /// hides characters can only be denied from a studio client.
    static func isWhole(_ p: PendingPermission) -> Bool {
        visible(p.detail) == p.detail && p.savePatterns.allSatisfy { visible($0) == $0 }
    }

    static func waitingJSON(_ p: PendingPermission, now: Date) -> StudioJSON {
        let whole = isWhole(p)
        return .object([
            ("kind", "permission"), ("title", .string(p.title)), ("detail", .string(p.detail)),
            ("since", .number(now.timeIntervalSince(p.askedAt).rounded())),
            ("id", .string(p.id)), ("host", .string(p.session.host)), ("session", .string(p.session.id)),
            ("action", .string(p.action)), ("shown", .string(visible(p.detail))), ("whole", .bool(whole)),
            ("patterns", .array(p.savePatterns.map { .string(visible($0)) })),
            // What the `permission` command accepts for this request.
            ("answers", .array(p.options.filter { whole || $0 == .reject }.map { .string($0.rawValue) })),
        ])
    }

    static func waitingJSON(_ q: PendingQuestion, now: Date) -> StudioJSON {
        .object([
            ("kind", "question"), ("title", .string(q.headline)), ("since", .number(now.timeIntervalSince(q.askedAt).rounded())),
            ("id", .string(q.id)), ("host", .string(q.session.host)), ("session", .string(q.session.id)),
        ])
    }

    /// The `permission` command: `{"op": "permission", "host", "request",
    /// "decision": "once" | "always" | "reject"}`, where `request` is the
    /// waiting entry's `id` (a command's own `id` is taken: over the socket
    /// it matches the reply to the command). Waits for the agent's side to
    /// take the answer, so a reply of `ok` means it was delivered.
    func answerPermission(_ json: StudioJSON, engine: GlanceEngine) throws {
        guard let id = json["request"]?.string, let host = json["host"]?.string else { throw StudioError("missing host or request") }
        guard let name = json["decision"]?.string, let decision = PermissionDecision(rawValue: name) else {
            throw StudioError("decision must be once, always or reject")
        }
        let store = engine.cockpit
        guard let permission = store.state.pendingPermissions.first(where: { $0.id == id && $0.session.host == host }) else {
            throw StudioError("no such request; it may have been answered already")
        }
        guard permission.options.contains(decision) else {
            throw StudioError("this request cannot be answered with \(name)")
        }
        guard decision == .reject || Studio.isWhole(permission) else {
            throw StudioError("this request hides characters; deny it here, or allow it where it is shown whole")
        }
        let done = DispatchSemaphore(value: 0)
        let failure = FailureBox()
        Task.detached {
            do { try await store.reply(to: permission, decision) } catch { failure.set("\(error)") }
            done.signal()
        }
        guard done.wait(timeout: .now() + 15) == .success else { throw StudioError("the agent did not take the answer in time") }
        if let message = failure.message { throw StudioError(message) }
    }
}

/// An error message handed out of a detached task.
private final class FailureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var message: String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func set(_ message: String) {
        lock.lock()
        value = message
        lock.unlock()
    }
}
