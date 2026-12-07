import Foundation

// Pending requests, messages and small response types from the OpenCode 2
// API. Decoding is deliberately loose (optional fields, `JSONValue` for open
// shapes) so a newer server never breaks the cockpit.

/// `permission.asked` / `GET /api/session/{id}/permission`: a tool is blocked
/// until someone answers.
public struct PermissionRequest: Codable, Equatable, Sendable, Identifiable {
    public struct Source: Codable, Equatable, Sendable {
        public var type: String?
        public var messageID: String?
        /// The tool call id, matching `session.tool.*` events.
        public var id: String?
    }

    public var id: String
    public var sessionID: String
    /// What the tool wants to do: `shell`, `edit`, `read`, `webfetch`, ...
    public var action: String
    /// What it wants to do it to: commands, paths, URLs.
    public var resources: [String]
    /// Patterns an "always" reply would save, e.g. `git status *`.
    public var save: [String]?
    public var source: Source?
    public var message: String?
    public var metadata: JSONValue?

    public init(id: String, sessionID: String, action: String, resources: [String], save: [String]? = nil, message: String? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.action = action
        self.resources = resources
        self.save = save
        self.message = message
    }

    enum CodingKeys: String, CodingKey { case id, sessionID, action, resources, save, source, message, metadata }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        action = (try? c.decode(String.self, forKey: .action)) ?? "unknown"
        resources = (try? c.decode([String].self, forKey: .resources)) ?? []
        save = try? c.decode([String].self, forKey: .save)
        source = try? c.decode(Source.self, forKey: .source)
        message = try? c.decode(String.self, forKey: .message)
        metadata = try? c.decode(JSONValue.self, forKey: .metadata)
    }
}

/// A form the server wants filled in. The question tool creates forms with
/// `metadata.kind == "question"` and one field per question.
public struct FormInfo: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var sessionID: String
    public var title: String?
    public var metadata: JSONValue?
    public var fields: [FormField]

    public init(id: String, sessionID: String, title: String? = nil, metadata: JSONValue? = nil, fields: [FormField]) {
        self.id = id
        self.sessionID = sessionID
        self.title = title
        self.metadata = metadata
        self.fields = fields
    }

    enum CodingKeys: String, CodingKey { case id, sessionID, title, metadata, fields }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        title = try? c.decode(String.self, forKey: .title)
        metadata = try? c.decode(JSONValue.self, forKey: .metadata)
        // Skip fields that do not decode instead of losing the whole form.
        let raw = (try? c.decode([JSONValue].self, forKey: .fields)) ?? []
        fields = raw.compactMap { value in
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return try? JSONDecoder().decode(FormField.self, from: data)
        }
    }

    /// `metadata.kind`, e.g. `question`.
    public var kind: String? { metadata?["kind"]?.string }
    /// The tool call that opened the form, when a tool did.
    public var toolCallID: String? { metadata?["tool"]?["id"]?.string }
}

public struct FormOption: Codable, Equatable, Hashable, Sendable {
    public var value: String
    public var label: String
    public var description: String?

    public init(value: String, label: String? = nil, description: String? = nil) {
        self.value = value
        self.label = label ?? value
        self.description = description
    }

    enum CodingKeys: String, CodingKey { case value, label, description }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let value = (try? c.decode(String.self, forKey: .value)) ?? (try? c.decode(String.self, forKey: .label)) ?? ""
        self.value = value
        label = (try? c.decode(String.self, forKey: .label)) ?? value
        description = try? c.decode(String.self, forKey: .description)
    }
}

public struct FormField: Codable, Equatable, Sendable {
    public var key: String
    /// `string`, `number`, `integer`, `boolean`, `multiselect` or `external`.
    public var type: String
    public var title: String?
    public var description: String?
    public var required: Bool?
    public var hidden: Bool?
    public var options: [FormOption]?
    /// Whether free text is accepted besides the options.
    public var custom: Bool?
    public var placeholder: String?
    public var minItems: Int?
    public var maxItems: Int?
    public var url: String?
    public var defaultValue: JSONValue?

    public init(key: String, type: String, title: String? = nil, description: String? = nil, options: [FormOption]? = nil, custom: Bool? = nil) {
        self.key = key
        self.type = type
        self.title = title
        self.description = description
        self.options = options
        self.custom = custom
    }

    enum CodingKeys: String, CodingKey {
        case key, type, title, description, required, hidden, options, custom, placeholder, minItems, maxItems, url
        case defaultValue = "default"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        type = (try? c.decode(String.self, forKey: .type)) ?? "string"
        title = try? c.decode(String.self, forKey: .title)
        description = try? c.decode(String.self, forKey: .description)
        required = try? c.decode(Bool.self, forKey: .required)
        hidden = try? c.decode(Bool.self, forKey: .hidden)
        options = try? c.decode([FormOption].self, forKey: .options)
        custom = try? c.decode(Bool.self, forKey: .custom)
        placeholder = try? c.decode(String.self, forKey: .placeholder)
        minItems = try? c.decode(Int.self, forKey: .minItems)
        maxItems = try? c.decode(Int.self, forKey: .maxItems)
        url = try? c.decode(String.self, forKey: .url)
        defaultValue = try? c.decode(JSONValue.self, forKey: .defaultValue)
    }
}

/// One entry of `GET /api/session/{id}/message`. Only what the cockpit uses
/// to rebuild "what is it doing now" after a reconnect.
public struct SessionMessage: Decodable, Equatable, Sendable {
    public struct Time: Decodable, Equatable, Sendable {
        public var created: Double?
        public var completed: Double?
    }

    public struct Part: Decodable, Equatable, Sendable {
        public struct State: Decodable, Equatable, Sendable {
            public var status: String?
            public var input: JSONValue?
        }
        public var type: String
        public var text: String?
        public var id: String?
        public var name: String?
        public var state: State?
    }

    public var id: String
    public var type: String
    public var time: Time?
    public var text: String?
    public var content: [Part]?
    public var outcome: String?
    public var error: ServerErrorInfo?

    enum CodingKeys: String, CodingKey { case id, type, time, text, content, outcome, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        type = (try? c.decode(String.self, forKey: .type)) ?? "unknown"
        time = try? c.decode(Time.self, forKey: .time)
        text = try? c.decode(String.self, forKey: .text)
        content = try? c.decode([Part].self, forKey: .content)
        outcome = try? c.decode(String.self, forKey: .outcome)
        error = try? c.decode(ServerErrorInfo.self, forKey: .error)
    }
}

/// `GET /api/command`: slash commands available in a project.
public struct CommandInfo: Codable, Equatable, Sendable {
    public var name: String
    public var description: String?
}

/// `POST /api/pair`.
public struct PairingCode: Codable, Equatable, Sendable {
    public var code: String
    /// Seconds until the code stops working.
    public var expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case code
        case expiresIn = "expires_in"
    }
}

/// Error body of a failed request: `{_tag, message, ...}`.
struct ServerErrorBody: Decodable {
    var tag: String?
    var message: String?

    enum CodingKeys: String, CodingKey {
        case tag = "_tag"
        case message
    }
}

/// How to answer a permission request.
public enum PermissionDecision: String, Codable, Sendable, CaseIterable {
    /// Allow this one call.
    case once
    /// Allow and save the rule (see `PermissionRequest.save`).
    case always
    case reject
}

/// How a prompt reaches a session that is already working.
public enum PromptDelivery: String, Codable, Sendable {
    /// Interject at the next step.
    case steer
    /// Wait until the current run finishes.
    case queue
}
