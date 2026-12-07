import Foundation

// Event payloads from `GET /api/event` (OpenCode 2.4.5). The envelope is
// `{id, type, created?, location?, metadata?, durable?, data}`, sent as SSE
// `data:` lines with no `event:` field. Every payload field except the ids
// the reducer keys on is optional, so servers that add or drop fields keep
// working; event types Glance does not know decode as `.other`.

public struct ModelRef: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var providerID: String
    public var variant: String?

    public init(id: String, providerID: String, variant: String? = nil) {
        self.id = id
        self.providerID = providerID
        self.variant = variant
    }

    /// `provider/model`, the form people type.
    public var qualified: String { "\(providerID)/\(id)" }

    /// Parses `provider/model`; a bare name has no provider and is rejected.
    public init?(qualified: String) {
        guard let slash = qualified.firstIndex(of: "/") else { return nil }
        let provider = String(qualified[..<slash])
        let model = String(qualified[qualified.index(after: slash)...])
        guard !provider.isEmpty, !model.isEmpty else { return nil }
        self.init(id: model, providerID: provider)
    }
}

/// `{type, message, status?, retryAfterMs?}` as used by failures and retries.
public struct ServerErrorInfo: Codable, Equatable, Sendable {
    public var type: String?
    public var message: String?
    public var status: Int?
    public var retryAfterMs: Double?

    public init(type: String? = nil, message: String? = nil, status: Int? = nil, retryAfterMs: Double? = nil) {
        self.type = type
        self.message = message
        self.status = status
        self.retryAfterMs = retryAfterMs
    }
}

public struct LocationRef: Codable, Equatable, Hashable, Sendable {
    public var directory: String
    public init(directory: String) { self.directory = directory }
}

public enum EventPayload {
    public struct SessionCreated: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var projectID: String?
        public var location: LocationRef?
        public var parentID: String?
        public var title: String?
        public var agent: String?
        public var model: ModelRef?
        public var slug: String?
    }

    public struct SessionRef: Decodable, Equatable, Sendable { public var sessionID: String }
    public struct Renamed: Decodable, Equatable, Sendable { public var sessionID: String; public var title: String? }
    public struct AgentSelected: Decodable, Equatable, Sendable { public var sessionID: String; public var agent: String? }
    public struct ModelSelected: Decodable, Equatable, Sendable { public var sessionID: String; public var model: ModelRef? }
    public struct Moved: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var location: LocationRef?
        public var projectID: String?
    }
    public struct Forked: Decodable, Equatable, Sendable { public var sessionID: String; public var parentID: String? }
    public struct Usage: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var cost: Double?
        public var tokens: TokenUsage?
    }
    public struct ExecutionFailed: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var error: ServerErrorInfo?
    }
    public struct Interrupted: Decodable, Equatable, Sendable { public var sessionID: String; public var reason: String? }
    public struct Retry: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var assistantMessageID: String?
        public var attempt: Int?
        /// When the retry fires, milliseconds since the epoch.
        public var at: Double?
        public var error: ServerErrorInfo?
    }
    public struct StepStarted: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var assistantMessageID: String?
        public var agent: String?
        public var model: ModelRef?
    }
    public struct StepEnded: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var assistantMessageID: String?
        public var finish: String?
        public var cost: Double?
        public var tokens: TokenUsage?
    }
    public struct StepFailed: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var assistantMessageID: String?
        public var error: ServerErrorInfo?
        public var tokens: TokenUsage?
    }
    public struct TextMark: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var assistantMessageID: String?
        public var ordinal: Int?
    }
    public struct TextDelta: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var assistantMessageID: String?
        public var ordinal: Int?
        public var delta: String
    }
    public struct TextEnded: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var assistantMessageID: String?
        public var ordinal: Int?
        public var text: String?
    }
    public struct ToolInputStarted: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var id: String
        public var name: String?
    }
    public struct ToolInputDelta: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var id: String
        public var delta: String?
    }
    public struct ToolCalled: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var id: String
        public var input: JSONValue?
    }
    public struct ToolFinished: Decodable, Equatable, Sendable {
        public var sessionID: String
        public var id: String
        public var error: ServerErrorInfo?
        public var content: [JSONValue]?
    }
    public struct Compaction: Decodable, Equatable, Sendable { public var sessionID: String; public var reason: String? }
    public struct InboxEnqueued: Decodable, Equatable, Sendable {
        public struct Item: Decodable, Equatable, Sendable {
            public struct Payload: Decodable, Equatable, Sendable { public var text: String? }
            public var type: String?
            public var payload: Payload?
            public var delivery: String?
        }
        public var sessionID: String
        public var inboxID: String
        public var item: Item?
    }
    public struct InboxRef: Decodable, Equatable, Sendable { public var sessionID: String; public var inboxID: String }
    public struct PermissionReplied: Decodable, Equatable, Sendable {
        public var sessionID: String?
        public var requestID: String
        public var reply: String?
    }
    public struct FormCreated: Decodable, Equatable, Sendable { public var form: FormInfo }
    public struct FormSettled: Decodable, Equatable, Sendable {
        public var id: String
        public var sessionID: String?
    }
    /// `session.status` from the spec (not seen from 2.4.5 in practice).
    public struct Status: Decodable, Equatable, Sendable {
        public struct Value: Decodable, Equatable, Sendable {
            public var type: String
            public var attempt: Int?
            public var message: String?
            public var next: Double?
        }
        public var sessionID: String
        public var status: Value
    }
    public struct Connected: Decodable, Equatable, Sendable { public var stream: String? }
}

/// A decoded event from one server.
public enum ServerEvent: Equatable, Sendable {
    case connected(EventPayload.Connected)
    case sessionCreated(EventPayload.SessionCreated)
    case sessionRenamed(EventPayload.Renamed)
    case sessionAgentSelected(EventPayload.AgentSelected)
    case sessionModelSelected(EventPayload.ModelSelected)
    case sessionMoved(EventPayload.Moved)
    case sessionForked(EventPayload.Forked)
    case sessionArchived(EventPayload.SessionRef)
    case sessionUnarchived(EventPayload.SessionRef)
    case sessionDeleted(EventPayload.SessionRef)
    case usageUpdated(EventPayload.Usage)
    case executionStarted(EventPayload.SessionRef)
    case executionSucceeded(EventPayload.SessionRef)
    case executionFailed(EventPayload.ExecutionFailed)
    case executionInterrupted(EventPayload.Interrupted)
    case retryScheduled(EventPayload.Retry)
    case stepStarted(EventPayload.StepStarted)
    case stepEnded(EventPayload.StepEnded)
    case stepFailed(EventPayload.StepFailed)
    case textStarted(EventPayload.TextMark)
    case textDelta(EventPayload.TextDelta)
    case textEnded(EventPayload.TextEnded)
    case reasoningStarted(EventPayload.TextMark)
    case reasoningDelta(EventPayload.TextDelta)
    case reasoningEnded(EventPayload.TextEnded)
    case toolInputStarted(EventPayload.ToolInputStarted)
    case toolInputDelta(EventPayload.ToolInputDelta)
    case toolCalled(EventPayload.ToolCalled)
    case toolSucceeded(EventPayload.ToolFinished)
    case toolFailed(EventPayload.ToolFinished)
    case compactionStarted(EventPayload.Compaction)
    case compactionEnded(EventPayload.Compaction)
    case inboxEnqueued(EventPayload.InboxEnqueued)
    case inboxDelivered(EventPayload.InboxRef)
    case inboxCancelled(EventPayload.InboxRef)
    case permissionAsked(PermissionRequest)
    case permissionReplied(EventPayload.PermissionReplied)
    case formCreated(EventPayload.FormCreated)
    case formReplied(EventPayload.FormSettled)
    case formCancelled(EventPayload.FormSettled)
    case sessionStatus(EventPayload.Status)
    case sessionIdle(EventPayload.SessionRef)
    /// A type Glance ignores, or a known type whose payload did not decode.
    case other(type: String)

    /// The session the event is about, when it has one.
    public var sessionID: String? {
        switch self {
        case .connected, .other: return nil
        case .sessionCreated(let p): return p.sessionID
        case .sessionRenamed(let p): return p.sessionID
        case .sessionAgentSelected(let p): return p.sessionID
        case .sessionModelSelected(let p): return p.sessionID
        case .sessionMoved(let p): return p.sessionID
        case .sessionForked(let p): return p.sessionID
        case .sessionArchived(let p), .sessionUnarchived(let p), .sessionDeleted(let p),
            .executionStarted(let p), .executionSucceeded(let p), .sessionIdle(let p):
            return p.sessionID
        case .usageUpdated(let p): return p.sessionID
        case .executionFailed(let p): return p.sessionID
        case .executionInterrupted(let p): return p.sessionID
        case .retryScheduled(let p): return p.sessionID
        case .stepStarted(let p): return p.sessionID
        case .stepEnded(let p): return p.sessionID
        case .stepFailed(let p): return p.sessionID
        case .textStarted(let p), .reasoningStarted(let p): return p.sessionID
        case .textDelta(let p), .reasoningDelta(let p): return p.sessionID
        case .textEnded(let p), .reasoningEnded(let p): return p.sessionID
        case .toolInputStarted(let p): return p.sessionID
        case .toolInputDelta(let p): return p.sessionID
        case .toolCalled(let p): return p.sessionID
        case .toolSucceeded(let p), .toolFailed(let p): return p.sessionID
        case .compactionStarted(let p), .compactionEnded(let p): return p.sessionID
        case .inboxEnqueued(let p): return p.sessionID
        case .inboxDelivered(let p), .inboxCancelled(let p): return p.sessionID
        case .permissionAsked(let p): return p.sessionID
        case .permissionReplied(let p): return p.sessionID
        case .formCreated(let p): return p.form.sessionID
        case .formReplied(let p), .formCancelled(let p): return p.sessionID
        case .sessionStatus(let p): return p.sessionID
        }
    }
}

/// One event with its envelope.
public struct EventEnvelope: Equatable, Sendable {
    public var id: String?
    public var type: String
    /// Milliseconds since the epoch; absent on `server.connected`.
    public var created: Double?
    public var directory: String?
    public var event: ServerEvent

    public init(id: String? = nil, type: String, created: Double? = nil, directory: String? = nil, event: ServerEvent) {
        self.id = id
        self.type = type
        self.created = created
        self.directory = directory
        self.event = event
    }

    public var createdDate: Date? { created.map { Date(timeIntervalSince1970: $0 / 1000) } }
}

public enum EventDecoder {
    private struct Head: Decodable {
        var id: String?
        var type: String
        var created: Double?
        var location: LocationRef?
    }

    private struct Body<T: Decodable>: Decodable { var data: T }

    /// Decodes one SSE `data:` payload. Returns nil only when the text is not
    /// an event envelope at all; an unknown or malformed payload becomes
    /// `.other(type:)` so the stream carries on.
    public static func decode(_ text: String) -> EventEnvelope? {
        decode(Data(text.utf8))
    }

    public static func decode(_ data: Data) -> EventEnvelope? {
        let decoder = JSONDecoder()
        guard let head = try? decoder.decode(Head.self, from: data) else { return nil }
        let event = (try? decodeEvent(type: head.type, data: data, decoder: decoder)) ?? .other(type: head.type)
        return EventEnvelope(id: head.id, type: head.type, created: head.created, directory: head.location?.directory, event: event)
    }

    private static func decodeEvent(type: String, data: Data, decoder: JSONDecoder) throws -> ServerEvent {
        func body<T: Decodable>(_: T.Type) throws -> T { try decoder.decode(Body<T>.self, from: data).data }
        typealias P = EventPayload
        switch type {
        case "server.connected": return .connected((try? body(P.Connected.self)) ?? P.Connected(stream: nil))
        case "session.created": return .sessionCreated(try body(P.SessionCreated.self))
        case "session.renamed": return .sessionRenamed(try body(P.Renamed.self))
        case "session.agent.selected": return .sessionAgentSelected(try body(P.AgentSelected.self))
        case "session.model.selected": return .sessionModelSelected(try body(P.ModelSelected.self))
        case "session.moved": return .sessionMoved(try body(P.Moved.self))
        case "session.forked": return .sessionForked(try body(P.Forked.self))
        case "session.archived": return .sessionArchived(try body(P.SessionRef.self))
        case "session.unarchived": return .sessionUnarchived(try body(P.SessionRef.self))
        case "session.deleted": return .sessionDeleted(try body(P.SessionRef.self))
        case "session.usage.updated": return .usageUpdated(try body(P.Usage.self))
        case "session.execution.started": return .executionStarted(try body(P.SessionRef.self))
        case "session.execution.succeeded": return .executionSucceeded(try body(P.SessionRef.self))
        case "session.execution.failed": return .executionFailed(try body(P.ExecutionFailed.self))
        case "session.execution.interrupted": return .executionInterrupted(try body(P.Interrupted.self))
        case "session.retry.scheduled": return .retryScheduled(try body(P.Retry.self))
        case "session.step.started": return .stepStarted(try body(P.StepStarted.self))
        case "session.step.ended": return .stepEnded(try body(P.StepEnded.self))
        case "session.step.failed": return .stepFailed(try body(P.StepFailed.self))
        case "session.text.started": return .textStarted(try body(P.TextMark.self))
        case "session.text.delta": return .textDelta(try body(P.TextDelta.self))
        case "session.text.ended": return .textEnded(try body(P.TextEnded.self))
        case "session.reasoning.started": return .reasoningStarted(try body(P.TextMark.self))
        case "session.reasoning.delta": return .reasoningDelta(try body(P.TextDelta.self))
        case "session.reasoning.ended": return .reasoningEnded(try body(P.TextEnded.self))
        case "session.tool.input.started": return .toolInputStarted(try body(P.ToolInputStarted.self))
        case "session.tool.input.delta": return .toolInputDelta(try body(P.ToolInputDelta.self))
        case "session.tool.called": return .toolCalled(try body(P.ToolCalled.self))
        case "session.tool.success": return .toolSucceeded(try body(P.ToolFinished.self))
        case "session.tool.failed": return .toolFailed(try body(P.ToolFinished.self))
        case "session.compaction.started": return .compactionStarted(try body(P.Compaction.self))
        case "session.compaction.ended", "session.compaction.failed": return .compactionEnded(try body(P.Compaction.self))
        case "session.inbox.enqueued": return .inboxEnqueued(try body(P.InboxEnqueued.self))
        case "session.inbox.delivered": return .inboxDelivered(try body(P.InboxRef.self))
        case "session.inbox.cancelled": return .inboxCancelled(try body(P.InboxRef.self))
        case "permission.asked": return .permissionAsked(try body(PermissionRequest.self))
        case "permission.replied": return .permissionReplied(try body(P.PermissionReplied.self))
        case "form.created": return .formCreated(try body(P.FormCreated.self))
        case "form.replied": return .formReplied(try body(P.FormSettled.self))
        case "form.cancelled": return .formCancelled(try body(P.FormSettled.self))
        case "session.status": return .sessionStatus(try body(P.Status.self))
        case "session.idle": return .sessionIdle(try body(P.SessionRef.self))
        default: return .other(type: type)
        }
    }
}
