import Foundation

/// What a hook decided, in the agent-neutral form the engine returns.
public enum HookDecision: Equatable, Sendable {
    case allow
    /// Allow and remember (only where the agent supports it).
    case always
    case deny(String?)
    /// Question answers by question text: the chosen option labels.
    case answered([String: [String]])

    /// Parses a request status from `GET /v1/agents/requests/{id}`. Nil for
    /// anything that is not a decision (pending, withdrawn, expired, junk).
    public static func from(_ reply: JSONValue) -> HookDecision? {
        switch reply["status"]?.string {
        case "allow": return .allow
        case "always": return .always
        case "deny": return .deny(reply["message"]?.string)
        case "answered":
            guard let object = reply["answers"]?.object, !object.isEmpty else { return nil }
            var answers: [String: [String]] = [:]
            for (key, value) in object {
                if let list = value.array { answers[key] = list.compactMap(\.string) } else if let one = value.string { answers[key] = [one] }
            }
            return answers.isEmpty ? nil : .answered(answers)
        default:
            return nil
        }
    }
}

/// What to do with one hook call.
public struct HookPlan {
    /// The report for `POST /v1/agents/report`.
    public var report: JSONValue
    /// Seconds to offer a permission or question on the board; 0 reports only.
    public var wait: Double

    public init(report: JSONValue, wait: Double = 0) {
        self.report = report
        self.wait = wait
    }
}

/// Turns one agent's hook payloads into reports and the board's decisions
/// back into what that agent expects on stdout.
public protocol HookAdapter {
    /// `claude`, `codex`.
    var kind: String { get }
    /// The report for this payload, or nil when the event is not interesting.
    func plan(_ payload: JSONValue, environment: [String: String]) -> HookPlan?
    /// The exact stdout that hands `decision` to the agent, or nil for none.
    func render(_ decision: HookDecision, payload: JSONValue) -> String?
    /// The report to send when the agent kills the hook while a request
    /// waits (nil: just withdraw it).
    func killedWhileWaiting(_ payload: JSONValue) -> JSONValue?
}

extension HookAdapter {
    public func killedWhileWaiting(_ payload: JSONValue) -> JSONValue? { nil }
}

/// Runs one hook call end to end. It never throws and never blocks longer
/// than the plan allows: any failure means "no decision" (empty stdout), so
/// the agent behaves as if Glance were not installed.
public final class HookRunner {
    public struct Result: Equatable {
        /// Print exactly this to stdout (empty: nothing).
        public var stdout: String
        /// What happened, for `GLANCE_HOOK_LOG` and tests.
        public var outcome: String
    }

    public let adapter: HookAdapter
    public let environment: [String: String]
    /// Makes the client; throws when Glance is not set up (no token).
    public var connect: () throws -> ControlClient
    /// Seconds for a plain report (connect plus reply).
    public var reportTimeout: Double = 2
    /// Longest single long-poll.
    public var pollSlice: Double = 20
    /// The request in flight, so a signal handler can withdraw it.
    public private(set) var activeRequest: (ControlClient, String, JSONValue)?
    private let lock = NSLock()

    public init(adapter: HookAdapter, environment: [String: String] = ProcessInfo.processInfo.environment, connect: @escaping () throws -> ControlClient) {
        self.adapter = adapter
        self.environment = environment
        self.connect = connect
    }

    public func run(input: Data) -> Result {
        guard !input.isEmpty, let payload = try? JSONValue.parse(input), payload.object != nil else {
            return Result(stdout: "", outcome: "ignored: input is not a JSON object")
        }
        guard let plan = adapter.plan(payload, environment: environment) else {
            return Result(stdout: "", outcome: "ignored: event")
        }
        guard let client = try? connect() else {
            return Result(stdout: "", outcome: "skipped: Glance is not set up")
        }
        var report = plan.report
        let waiting = plan.wait > 0
        if waiting, case .object(var o) = report {
            o["wait"] = .bool(true)
            o["timeout"] = .number(plan.wait.rounded(.up))
            report = .object(o)
        }
        let reply: JSONValue
        do {
            reply = try client.call("POST", "/v1/agents/report", report, timeout: reportTimeout)
        } catch {
            return Result(stdout: "", outcome: "engine unreachable: \(error)")
        }
        guard waiting else { return Result(stdout: "", outcome: "reported") }
        guard reply["status"]?.string == "pending", let id = reply["request"]?.string, !id.isEmpty else {
            return Result(stdout: "", outcome: "no board: \(reply["status"]?.string ?? "?")")
        }
        return wait(for: id, client: client, payload: payload, seconds: plan.wait)
    }

    private func wait(for id: String, client: ControlClient, payload: JSONValue, seconds: Double) -> Result {
        setActive((client, id, payload))
        defer { setActive(nil) }
        let deadline = Date().addingTimeInterval(seconds)
        let path = "/v1/agents/requests/" + ControlClient.escape(id)
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { break }
            let slice = max(1, min(pollSlice, left.rounded(.up)))
            let reply: JSONValue
            do {
                reply = try client.call("GET", path + "?wait=\(Int(slice))", timeout: slice + 5)
            } catch {
                // The engine went away while we waited: nobody can answer.
                return Result(stdout: "", outcome: "engine lost while waiting: \(error)")
            }
            let status = reply["status"]?.string ?? "?"
            if status == "pending" { continue }
            guard let decision = HookDecision.from(reply) else {
                return Result(stdout: "", outcome: "no decision: \(status)")
            }
            guard let out = adapter.render(decision, payload: payload) else {
                return Result(stdout: "", outcome: "decision \(status) not expressible")
            }
            return Result(stdout: out, outcome: "decided: \(status)")
        }
        // Our window closed: the agent's own prompt is in charge now.
        withdraw(client, id, inTerminal: true)
        return Result(stdout: "", outcome: "timed out")
    }

    /// Takes the request off the board (best effort, short timeout).
    /// `inTerminal` notes that the agent's own prompt is now waiting.
    public func withdraw(_ client: ControlClient, _ id: String, inTerminal: Bool) {
        let path = "/v1/agents/requests/" + ControlClient.escape(id) + (inTerminal ? "?terminal=1" : "")
        _ = try? client.call("DELETE", path, timeout: 1)
    }

    /// Called from a signal handler's queue: withdraw what is in flight.
    /// The agent killed the hook (the user interrupted, or the request was
    /// cancelled), so nothing is left waiting in its terminal either.
    /// Returns whether a request was in flight.
    @discardableResult
    public func abandon() -> Bool {
        guard let (client, id, payload) = lock.locked({ activeRequest }) else { return false }
        withdraw(client, id, inTerminal: false)
        if let report = adapter.killedWhileWaiting(payload) {
            _ = try? client.call("POST", "/v1/agents/report", report, timeout: 1)
        }
        return true
    }

    private func setActive(_ value: (ControlClient, String, JSONValue)?) {
        lock.locked { activeRequest = value }
    }
}

extension NSLock {
    @discardableResult
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

/// Building blocks for reports.
enum Report {
    static func object(_ pairs: [(String, JSONValue?)]) -> JSONValue {
        var o: [String: JSONValue] = [:]
        for (k, v) in pairs {
            guard let v, v != .null else { continue }
            if case .string(let s) = v, s.isEmpty { continue }
            o[k] = v
        }
        return .object(o)
    }

    static func string(_ s: String?) -> JSONValue? { s.map { .string($0) } }
    static func number(_ d: Double?) -> JSONValue? { d.map { .number($0) } }
    static func now() -> JSONValue { .number((Date().timeIntervalSince1970 * 1000).rounded() / 1000) }
}
