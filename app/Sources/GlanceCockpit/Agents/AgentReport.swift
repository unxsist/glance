import Foundation

/// One report from an agent that is not OpenCode: a Claude Code or Codex hook
/// (through `glancectl hook`), or any script using the generic API
/// (`POST /v1/agents/report`, `glancectl agent report`).
///
/// Every field but `agent` and `session` is optional; a report only changes
/// what it carries. See `docs/agents.md` for the wire format.
public struct AgentReport: Codable, Equatable, Sendable {
    /// What happened. Unknown values are treated as `update`.
    public enum Event: String, Codable, Sendable, CaseIterable {
        /// The session exists (started, resumed, or first seen).
        case start
        /// The user sent a message: a run starts.
        case prompt
        /// A tool is about to run (`tool` says which).
        case tool
        /// A tool finished; `toolFailed` when it failed.
        case toolDone, toolFailed
        /// The agent is waiting on the user somewhere the board cannot
        /// answer (`waiting` says what for).
        case waiting
        /// A permission request (`permission`); with `wait` the board shows it.
        case permission
        /// A multiple-choice question (`question`); with `wait` the board shows it.
        case question
        /// The agent is thinking or writing.
        case thinking, writing, compacting
        /// The run finished and the agent waits for the next message.
        case done
        /// The run failed (`error` says why).
        case failed
        /// The run was interrupted.
        case interrupted
        /// The session is over (process exited, `/clear`, ...).
        case end
        /// Only update the fields that are present.
        case update

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Event.parse(raw)
        }

        /// Accepts a few spellings (`tool_done`, `tool-done`, `stop`, `idle`).
        public static func parse(_ raw: String) -> Event {
            let key = raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
            switch key {
            case "start", "started", "sessionstart", "seen", "resume": return .start
            case "prompt", "userprompt", "userpromptsubmit", "running", "run": return .prompt
            case "tool", "pretooluse", "toolstart": return .tool
            case "tooldone", "posttooluse", "toolend": return .toolDone
            case "toolfailed", "posttoolusefailure", "toolerror": return .toolFailed
            case "waiting", "blocked", "needsyou": return .waiting
            case "permission", "permissionrequest", "approval": return .permission
            case "question", "ask": return .question
            case "thinking": return .thinking
            case "writing": return .writing
            case "compacting", "precompact": return .compacting
            case "done", "stop", "idle", "finished", "succeeded": return .done
            case "failed", "error", "stopfailure": return .failed
            case "interrupted", "interrupt", "cancelled", "canceled": return .interrupted
            case "end", "ended", "sessionend", "exit", "closed": return .end
            default: return .update
            }
        }
    }

    public struct Tool: Codable, Equatable, Sendable {
        /// The tool's name as the agent calls it (`Bash`, `apply_patch`, ...).
        public var name: String
        /// The agent's id for this call, to pair start and end.
        public var id: String?
        /// The arguments (strings may be cut short by the reporter).
        public var input: JSONValue?
        /// A ready summary; when missing one is made from `input`.
        public var summary: String?
        /// An error message for `toolFailed`.
        public var error: String?

        public init(name: String, id: String? = nil, input: JSONValue? = nil, summary: String? = nil, error: String? = nil) {
            self.name = name
            self.id = id
            self.input = input
            self.summary = summary
            self.error = error
        }
    }

    public struct Permission: Codable, Equatable, Sendable {
        /// The tool or action (`Bash`, `apply_patch`, `deploy`).
        public var action: String
        /// Headline, e.g. "Run command"; made from `action` when missing.
        public var title: String?
        /// Exactly what: the command, the file, the URL.
        public var detail: String?
        public var input: JSONValue?
        /// What "always" would allow; offers ALWAYS only when present.
        public var always: [String]?
        public var message: String?
        /// A key that pairs this request with the tool's later `toolDone`,
        /// so a request answered in the terminal leaves the board.
        public var key: String?

        public init(action: String, title: String? = nil, detail: String? = nil, input: JSONValue? = nil, always: [String]? = nil, message: String? = nil, key: String? = nil) {
            self.action = action
            self.title = title
            self.detail = detail
            self.input = input
            self.always = always
            self.message = message
            self.key = key
        }
    }

    public struct Question: Codable, Equatable, Sendable {
        public struct Item: Codable, Equatable, Sendable {
            public struct Option: Codable, Equatable, Sendable {
                public var label: String
                public var description: String?
                public init(label: String, description: String? = nil) {
                    self.label = label
                    self.description = description
                }
            }

            /// The full question; also the key its answer comes back under.
            public var question: String
            /// A short header ("Framework").
            public var header: String?
            public var options: [Option]
            public var multiSelect: Bool?

            public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool? = nil) {
                self.question = question
                self.header = header
                self.options = options
                self.multiSelect = multiSelect
            }
        }

        public var title: String?
        public var questions: [Item]
        public var key: String?

        public init(title: String? = nil, questions: [Item], key: String? = nil) {
            self.title = title
            self.questions = questions
            self.key = key
        }
    }

    /// Token counts. With `cumulative` they replace the session's totals;
    /// otherwise they are added (and `output` feeds the throughput meters).
    public struct Tokens: Codable, Equatable, Sendable {
        public var input: Double?
        public var output: Double?
        public var reasoning: Double?
        public var cacheRead: Double?
        public var cacheWrite: Double?
        public var cumulative: Bool?
        /// Ids of the model messages these counts cover; ones already seen
        /// are skipped, so a reporter may send overlapping windows.
        public var messages: [String]?

        public init(input: Double? = nil, output: Double? = nil, reasoning: Double? = nil, cacheRead: Double? = nil, cacheWrite: Double? = nil, cumulative: Bool? = nil, messages: [String]? = nil) {
            self.input = input
            self.output = output
            self.reasoning = reasoning
            self.cacheRead = cacheRead
            self.cacheWrite = cacheWrite
            self.cumulative = cumulative
            self.messages = messages
        }
    }

    /// Usage of one model message (Claude Code transcripts), deduplicated
    /// by `id` across reports.
    public struct Usage: Codable, Equatable, Sendable {
        public var id: String
        public var input: Double?
        public var output: Double?
        public var cacheRead: Double?
        public var cacheWrite: Double?

        public init(id: String, input: Double? = nil, output: Double? = nil, cacheRead: Double? = nil, cacheWrite: Double? = nil) {
            self.id = id
            self.input = input
            self.output = output
            self.cacheRead = cacheRead
            self.cacheWrite = cacheWrite
        }
    }

    public var agent: AgentKind
    public var session: String
    public var event: Event?
    /// Unix seconds when it happened (the reporter's clock); default: arrival.
    public var at: Double?

    public var directory: String?
    public var title: String?
    /// `provider/model` or a bare model name.
    public var model: String?
    /// Sub-agent or mode name, e.g. `plan`.
    public var mode: String?
    /// Host name of the computer it runs on.
    public var machine: String?
    /// Process id of the agent (on `machine`), so its exit is noticed.
    public var pid: Int32?
    /// The parent session, for subagents.
    public var parent: String?
    /// The T3 Code thread the agent runs in (`T3CODE_THREAD_ID` in its
    /// environment), so the cockpit shows it once: see `docs/t3.md`.
    public var t3Thread: String?

    public var tool: Tool?
    /// Free text for the activity line.
    public var activity: String?
    /// For `waiting`: what it waits for.
    public var waitingFor: String?
    /// What the user sent (`prompt`).
    public var prompt: String?
    /// The latest assistant text.
    public var message: String?
    public var error: String?

    /// Total spend in dollars so far (replaces the session's).
    public var cost: Double?
    public var tokens: Tokens?
    public var usage: [Usage]?
    /// The plan's limit windows as the agent reports them (Claude Code's
    /// status line). They belong to the account, not the session: stored
    /// per agent kind, they never change a session's status.
    public var limits: [LimitWindow]?
    /// Percent of the context window in use, 0 to 100.
    public var contextPercent: Double?

    public var permission: Permission?
    public var question: Question?
    /// Show the permission or question on the board and wait for an answer
    /// (the reply carries a request id to poll).
    public var wait: Bool?
    /// Seconds the board offers the request before it expires (max 3600).
    public var timeout: Double?

    /// What the board may do; default: what this kind supports.
    public var capabilities: [String]?
    /// Seconds without reports before the session is dropped (default
    /// 2 hours, or 15 minutes after it ended).
    public var ttl: Double?

    public init(agent: AgentKind, session: String, event: Event? = nil) {
        self.agent = agent
        self.session = session
        self.event = event
    }

    /// Decodes a report from JSON. `agent` and `session` are required.
    public static func decode(_ data: Data) throws -> AgentReport {
        try JSONDecoder().decode(AgentReport.self, from: data)
    }
}
