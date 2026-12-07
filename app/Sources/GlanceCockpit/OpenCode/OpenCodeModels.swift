import Foundation

// Shapes follow the OpenCode 2 HTTP API (https://opencode.ai/docs/openapi.json).
// Only the fields Glance uses are decoded, and everything the spec marks
// optional stays optional, so new server fields never break decoding.

public struct ServerInfo: Codable, Equatable, Sendable {
    public var version: String
    public var pid: Int?
    public var hostname: String?
    public var urls: [String]?
}

public struct TokenUsage: Codable, Equatable, Sendable {
    public struct Cache: Codable, Equatable, Sendable {
        public var read: Double
        public var write: Double

        public init(read: Double = 0, write: Double = 0) {
            self.read = read
            self.write = write
        }
    }

    public init(input: Double = 0, output: Double = 0, reasoning: Double = 0, cache: Cache? = nil) {
        self.input = input
        self.output = output
        self.reasoning = reasoning
        self.cache = cache
    }

    public var input: Double
    public var output: Double
    public var reasoning: Double
    public var cache: Cache?

    /// Everything the model read or wrote, cached or not.
    public var total: Double {
        input + output + reasoning + (cache?.read ?? 0) + (cache?.write ?? 0)
    }
}

public struct SessionInfo: Codable, Equatable, Sendable, Identifiable {
    public typealias Model = ModelRef

    public struct Time: Codable, Equatable, Sendable {
        /// Milliseconds since the Unix epoch.
        public var created: Double
        public var updated: Double
        /// When the current run started, while one is running.
        public var busy: Double?
        public var archived: Double?
    }

    public struct Location: Codable, Equatable, Sendable {
        public var directory: String
    }

    public var id: String
    public var parentID: String?
    public var projectID: String?
    public var agent: String?
    public var model: ModelRef?
    public var cost: Double?
    public var tokens: TokenUsage?
    /// `succeeded`, `failed` or `interrupted`; absent while a session has never finished a run.
    public var outcome: String?
    public var time: Time?
    public var title: String?
    public var location: Location?

    /// Last path component of the session's working directory.
    public var projectName: String {
        guard let directory = location?.directory, !directory.isEmpty else { return "?" }
        return URL(fileURLWithPath: directory).lastPathComponent
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return id
    }
}

struct DataEnvelope<T: Decodable>: Decodable {
    var data: T
}

struct ActiveState: Decodable {
    var type: String
}
