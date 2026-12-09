import Foundation
import GlanceCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum T3Error: Error, Equatable, CustomStringConvertible {
    /// The server refused the credential (expired, revoked, or not one of its own).
    case unauthorized
    /// The server has no such tool (an older or newer T3, or a setting that hides it).
    case toolMissing(String)
    /// The tool ran and said no; the text is the server's.
    case tool(String)
    case http(Int)
    /// No answer at all: the server is down or unreachable.
    case unreachable(String)
    /// An answer this client does not understand.
    case unexpected(String)
    /// The `t3` command could not make a pairing code.
    case command(String)

    public var description: String {
        switch self {
        case .unauthorized: return "T3 Code refused the sign-in"
        case .toolMissing(let name): return "this T3 Code has no \(name)"
        case .tool(let message): return message
        case .http(let status): return "HTTP \(status) from T3 Code"
        case .unreachable(let reason): return "T3 Code does not answer: \(reason)"
        case .unexpected(let what): return "unexpected answer from T3 Code: \(what)"
        case .command(let message): return message
        }
    }
}

/// What `/.well-known/t3/environment` says, without signing in.
public struct T3Environment: Equatable, Sendable {
    public var id: String
    /// The name T3 shows for this machine.
    public var label: String
    public var version: String?
}

/// Another machine a T3 server is linked to and can reach through itself.
public struct T3Link: Equatable, Sendable {
    public var environmentID: String
    public var label: String
    /// `reachable`, `unreachable` or `expired`.
    public var status: String
    public var isReachable: Bool { status == "reachable" }
}

public struct T3Project: Equatable, Sendable {
    public var id: String
    public var title: String
    public var workspaceRoot: String?

    public init(id: String, title: String, workspaceRoot: String? = nil) {
        self.id = id
        self.title = title
        self.workspaceRoot = workspaceRoot
    }
}

/// One row of `t3_thread_list`.
public struct T3Thread: Equatable, Sendable {
    public var id: String
    public var projectID: String?
    public var title: String
    /// `idle`, `preparing`, `queued`, `starting`, `running`, `waiting`,
    /// `completed`, `interrupted`, `failed`, `cancelled`, `rolled_back`.
    public var status: String
    public var providerInstanceID: String?
    public var model: String?
    public var parentID: String?
    /// How many timeline items it has, to read it from its end.
    public var itemCount: Int?
    public var createdAt: Date?
    public var updatedAt: Date?

    public init(
        id: String, projectID: String? = nil, title: String, status: String, providerInstanceID: String? = nil, model: String? = nil,
        parentID: String? = nil, itemCount: Int? = nil, createdAt: Date? = nil, updatedAt: Date? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.status = status
        self.providerInstanceID = providerInstanceID
        self.model = model
        self.parentID = parentID
        self.itemCount = itemCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// Statuses of a thread whose run has not ended.
    public static let activeStatuses = ["preparing", "queued", "starting", "running", "waiting"]
    public var isActive: Bool { T3Thread.activeStatuses.contains(status) }
}

/// One timeline item of `t3_thread_read` (`view: activity`).
public struct T3Item: Equatable, Sendable {
    /// `user_message`, `assistant_message`, `reasoning`, `command_execution`,
    /// `file_change`, `approval_request`, `user_input_request`, `error`, ...
    public var type: String
    /// `pending`, `running`, `waiting`, `completed`, `failed`, ...
    public var status: String
    public var title: String?
    public var text: String?
    public var id: String?
    public var updatedAt: Date?

    public init(type: String, status: String, title: String? = nil, text: String? = nil, id: String? = nil, updatedAt: Date? = nil) {
        self.type = type
        self.status = status
        self.title = title
        self.text = text
        self.id = id
        self.updatedAt = updatedAt
    }

    var isOpen: Bool { ["pending", "running", "waiting", "idle"].contains(status) }
}

/// A question a thread waits on (`t3_pending_request`).
public struct T3Question: Equatable, Sendable {
    public var requestID: String
    public var header: String?
    public var question: String
    public var options: [String]

    public init(requestID: String, header: String? = nil, question: String, options: [String] = []) {
        self.requestID = requestID
        self.header = header
        self.question = question
        self.options = options
    }
}

/// What a thread is doing now, from `t3_thread_read`.
public struct T3ThreadDetail: Equatable, Sendable {
    /// Approvals and questions waiting on the user, together.
    public var pendingRequests: Int
    public var worktreePath: String?
    public var runStartedAt: Date?
    public var runEndedAt: Date?
    /// The latest timeline items, oldest first.
    public var items: [T3Item]
    public var questions: [T3Question]

    public init(
        pendingRequests: Int = 0, worktreePath: String? = nil, runStartedAt: Date? = nil, runEndedAt: Date? = nil,
        items: [T3Item] = [], questions: [T3Question] = []
    ) {
        self.pendingRequests = pendingRequests
        self.worktreePath = worktreePath
        self.runStartedAt = runStartedAt
        self.runEndedAt = runEndedAt
        self.items = items
        self.questions = questions
    }
}

/// A sign-in to one T3 server's `/mcp`.
public struct T3Credential: Codable, Equatable, Sendable {
    public var token: String
    public var expiresAt: Date
    public var environmentID: String?

    public init(token: String, expiresAt: Date, environmentID: String? = nil) {
        self.token = token
        self.expiresAt = expiresAt
        self.environmentID = environmentID
    }
}

/// Client for a T3 Code server's `/mcp` endpoint: the tools T3 gives outside
/// agents (and its own `t3 thread` command), which also reach the machines
/// the server is linked to. Read-only here. See `docs/t3.md`.
public final class T3Client: @unchecked Sendable {
    public let origin: URL
    private let token: String
    private let session: URLSession
    private let lock = NSLock()
    private var mcpSession: String?
    private var opened = false
    private var nextID = 0

    public init(origin: URL, token: String, session: URLSession = .shared) {
        self.origin = origin
        self.token = token
        self.session = session
    }

    // MARK: Without a sign-in

    /// Asks a server who it is. Works without a credential, so it also tells
    /// a T3 server from anything else on that port before a code is sent.
    public static func environment(at origin: URL, session: URLSession = .shared) async throws -> T3Environment {
        var request = URLRequest(url: url(origin, "/.well-known/t3/environment"))
        request.timeoutInterval = 8
        let (data, status) = try await send(request, session: session)
        guard status == 200, let json = try? JSONDecoder().decode(JSONValue.self, from: data),
              let id = json["environmentId"]?.string
        else { throw status == 200 ? T3Error.unexpected("no environment id") : T3Error.http(status) }
        return T3Environment(id: id, label: json["label"]?.string ?? "T3 Code", version: json["serverVersion"]?.string)
    }

    /// Trades a one-time pairing code for a read-only `/mcp` credential, the
    /// way an outside agent signs in: register a client, approve it with
    /// the code, redeem the grant. T3 lists the result under Settings →
    /// Sharing & access, where it can be revoked.
    public static func signIn(
        origin: URL, pairingCode: String, clientName: String = "Glance", session: URLSession = .shared, now: Date = Date()
    ) async throws -> T3Credential {
        let redirect = "http://127.0.0.1:1/glance"
        let resource = url(origin, "/mcp").absoluteString
        let registered = try await postJSON(origin, "/oauth/mcp/register", .object([
            "client_name": .string(clientName), "redirect_uris": .array([.string(redirect)]), "token_endpoint_auth_method": .string("none"),
        ]), session: session)
        guard let clientID = registered["client_id"]?.string else { throw T3Error.unexpected("no client id") }
        let pkce = T3Crypto.pkce()
        let authorization: JSONValue = .object([
            "response_type": .string("code"), "client_id": .string(clientID), "redirect_uri": .string(redirect),
            "code_challenge": .string(pkce.challenge), "code_challenge_method": .string("S256"), "state": .string("glance"),
            "resource": .string(resource),
        ])
        let decided = try await postJSON(origin, "/oauth/mcp/decision", .object([
            "authorization": authorization,
            "decision": .object(["_tag": .string("pairing-code"), "access": .string("read-only"), "code": .string(pairingCode)]),
        ]), session: session)
        guard let redirectTo = decided["redirectTo"]?.string, let components = URLComponents(string: redirectTo),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value
        else {
            let reason = URLComponents(string: decided["redirectTo"]?.string ?? "")?.queryItems?.first { $0.name == "error_description" || $0.name == "error" }?.value
            throw T3Error.tool(reason ?? "the pairing code was not accepted")
        }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"), URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: redirect), URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code_verifier", value: pkce.verifier), URLQueryItem(name: "resource", value: resource),
        ]
        var request = URLRequest(url: url(origin, "/oauth/mcp/token"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, status) = try await send(request, session: session)
        guard status == 200, let json = try? JSONDecoder().decode(JSONValue.self, from: data), let token = json["access_token"]?.string else {
            throw failure(status, data)
        }
        let lifetime = json["expires_in"]?.number ?? 86400
        return T3Credential(token: token, expiresAt: now.addingTimeInterval(lifetime))
    }

    // MARK: Tools

    public func environment() async throws -> T3Environment {
        let r = try await call("t3_environment_read")
        guard let id = r["environmentId"]?.string else { throw T3Error.unexpected("t3_environment_read") }
        return T3Environment(id: id, label: r["label"]?.string ?? "T3 Code", version: r["serverVersion"]?.string)
    }

    /// The machines this server is linked to. Empty when it has none, or
    /// when "Linked environments" is off there (the tool is then hidden).
    public func links() async throws -> [T3Link] {
        do {
            let r = try await call("t3_environment_links")
            return (r["links"]?.array ?? []).compactMap { link in
                guard let id = link["environmentId"]?.string else { return nil }
                return T3Link(environmentID: id, label: link["label"]?.string ?? id, status: link["status"]?.string ?? "unreachable")
            }
        } catch T3Error.toolMissing {
            return []
        }
    }

    public func projects(environment: String? = nil) async throws -> [T3Project] {
        var out: [T3Project] = []
        var cursor: Double? = 0
        while let at = cursor, out.count < 1000 {
            let r = try await call("t3_project_list", ["cursor": .number(at), "limit": .number(100)], environment: environment)
            for p in r["projects"]?.array ?? [] {
                guard let id = p["id"]?.string else { continue }
                out.append(T3Project(id: id, title: p["title"]?.string ?? "", workspaceRoot: p["workspaceRoot"]?.string))
            }
            cursor = r["nextCursor"]?.number
        }
        return out
    }

    /// Threads, newest first. `statuses` narrows to those; `unsettled`
    /// leaves out what the user filed away.
    public func threads(environment: String? = nil, statuses: [String]? = nil, unsettled: Bool = false, limit: Int = 50) async throws -> [T3Thread] {
        var out: [T3Thread] = []
        var cursor: Double? = 0
        while let at = cursor, out.count < limit {
            var arguments: [String: JSONValue] = ["allProjects": .bool(true), "cursor": .number(at), "limit": .number(Double(min(100, limit - out.count)))]
            if let statuses { arguments["statuses"] = .array(statuses.map { .string($0) }) }
            if unsettled { arguments["settled"] = .bool(false) }
            let r = try await call("t3_thread_list", arguments, environment: environment)
            let page = (r["threads"]?.array ?? []).compactMap(T3Client.thread)
            out += page
            cursor = page.isEmpty ? nil : r["nextCursor"]?.number
        }
        return out
    }

    /// What a thread does now: its newest `tail` timeline items, how many
    /// requests wait on the user, and the questions among them.
    public func detail(thread: T3Thread, environment: String? = nil, tail: Int = 8) async throws -> T3ThreadDetail {
        var arguments: [String: JSONValue] = ["threadId": .string(thread.id), "view": .string("activity"), "limit": .number(Double(tail)), "maxCharsPerItem": .number(600), "runLimit": .number(1)]
        if let itemCount = thread.itemCount, itemCount > tail { arguments["afterPosition"] = .number(Double(itemCount - tail - 1)) }
        let r = try await call("t3_thread_read", arguments, environment: environment)
        let info = r["thread"]
        let run = r["recentRuns"]?.array?.last
        var detail = T3ThreadDetail(
            pendingRequests: Int(info?["pendingRequestCount"]?.number ?? 0), worktreePath: info?["worktreePath"]?.string,
            runStartedAt: T3Client.date(run?["startedAt"]) ?? T3Client.date(run?["requestedAt"]), runEndedAt: T3Client.date(run?["completedAt"]),
            items: (r["items"]?.array ?? []).compactMap { item in
                guard let type = item["type"]?.string else { return nil }
                return T3Item(type: type, status: item["status"]?.string ?? "completed", title: item["title"]?.string, text: item["text"]?.string,
                              id: item["itemId"]?.string, updatedAt: T3Client.date(item["updatedAt"]))
            })
        if detail.pendingRequests > 0 {
            // Approvals are not listed by this tool; what remains after the
            // questions is an approval (or another request T3 shows itself).
            let listed = try? await call("t3_pending_request", ["action": .string("list"), "threadId": .string(thread.id)], environment: environment)
            for id in (listed?["requestIds"]?.array ?? []).compactMap(\.string).prefix(3) {
                guard let read = try? await call("t3_pending_request", ["action": .string("read"), "threadId": .string(thread.id), "requestId": .string(id)], environment: environment)
                else { continue }
                for q in read["questions"]?.array ?? [] {
                    guard let text = q["question"]?.string else { continue }
                    detail.questions.append(T3Question(
                        requestID: id, header: q["header"]?.string, question: text,
                        options: (q["options"]?.array ?? []).compactMap { $0["label"]?.string }))
                }
            }
        }
        return detail
    }

    /// Which agent each provider instance runs (`claudeAgent`, `codex`, ...),
    /// by instance id.
    public func providerDrivers(environment: String? = nil) async throws -> [String: String] {
        let r = try await call("orchestrator_capabilities", [:], environment: environment)
        var out: [String: String] = [:]
        for p in r["providers"]?.array ?? [] {
            if let id = p["providerInstanceId"]?.string, let driver = p["driverKind"]?.string { out[id] = driver }
        }
        return out
    }

    static func thread(_ t: JSONValue) -> T3Thread? {
        guard let id = t["threadId"]?.string else { return nil }
        return T3Thread(
            id: id, projectID: t["projectId"]?.string, title: t["title"]?.string ?? "", status: t["status"]?.string ?? "idle",
            providerInstanceID: t["providerInstanceId"]?.string, model: t["model"]?.string, parentID: t["parentThreadId"]?.string,
            itemCount: t["itemCount"]?.number.map { Int($0) }, createdAt: date(t["createdAt"]), updatedAt: date(t["updatedAt"]))
    }

    static func date(_ value: JSONValue?) -> Date? {
        guard let text = value?.string else { return nil }
        return iso.withLock { $0.fractional.date(from: text) ?? $0.plain.date(from: text) }
    }

    private final class Formatters: @unchecked Sendable {
        let lock = NSLock()
        let fractional = ISO8601DateFormatter()
        let plain = ISO8601DateFormatter()
        init() { fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
        func withLock<T>(_ body: (Formatters) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(self)
        }
    }
    private static let iso = Formatters()

    // MARK: MCP

    /// Calls a tool and returns its structured result. `environment` runs it
    /// on a linked machine instead.
    public func call(_ tool: String, _ arguments: [String: JSONValue] = [:], environment: String? = nil) async throws -> JSONValue {
        var arguments = arguments
        if let environment { arguments["environmentId"] = .string(environment) }
        let params: JSONValue = .object(["name": .string(tool), "arguments": .object(arguments)])
        let result: JSONValue
        do {
            result = try await rpc("tools/call", params)
        } catch T3Error.tool(let message) where message.contains("not found") && message.contains(tool) {
            throw T3Error.toolMissing(tool)
        }
        if result["isError"]?.bool == true {
            let text = result["content"]?.array?.compactMap { $0["text"]?.string }.first ?? "the tool failed"
            // Failures arrive as JSON with a message, or as plain text.
            let parsed = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?["message"]?.string
            throw T3Error.tool(parsed ?? text)
        }
        if let structured = result["structuredContent"] { return structured }
        if let text = result["content"]?.array?.compactMap({ $0["text"]?.string }).first,
           let parsed = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) {
            return parsed
        }
        throw T3Error.unexpected(tool)
    }

    private func rpc(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        if !isOpen() { try await initialize() }
        do {
            return try await post(method, params)
        } catch T3Error.http(let status) where status == 404 || status == 400 {
            // The server forgot our MCP session (it restarted): open another.
            setSession(nil)
            try await initialize()
            return try await post(method, params)
        }
    }

    private func initialize() async throws {
        _ = try await post("initialize", .object([
            "protocolVersion": .string("2025-06-18"), "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("glance"), "version": .string("1")]),
        ]))
        _ = try? await post("notifications/initialized", .object([:]), notification: true)
        setOpen()
    }

    private func setOpen() {
        lock.lock()
        opened = true
        lock.unlock()
    }

    private func isOpen() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    private func nextRequest() -> (id: Int, session: String?) {
        lock.lock()
        defer { lock.unlock() }
        nextID += 1
        return (nextID, mcpSession)
    }

    private func setSession(_ value: String?) {
        lock.lock()
        mcpSession = value
        if value == nil { opened = false }
        lock.unlock()
    }

    private func post(_ method: String, _ params: JSONValue, notification: Bool = false) async throws -> JSONValue {
        let (id, mcp) = nextRequest()
        var body: [String: JSONValue] = ["jsonrpc": .string("2.0"), "method": .string(method), "params": params]
        if !notification { body["id"] = .number(Double(id)) }
        var request = URLRequest(url: T3Client.url(origin, "/mcp"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let mcp { request.setValue(mcp, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        let (data, response) = try await T3Client.sendRaw(request, session: session)
        if response.statusCode == 401 || response.statusCode == 403 { throw T3Error.unauthorized }
        guard (200..<300).contains(response.statusCode) else { throw T3Error.http(response.statusCode) }
        if let opened = response.value(forHTTPHeaderField: "Mcp-Session-Id"), !opened.isEmpty { setSession(opened) }
        if notification || data.isEmpty { return .null }
        guard let message = T3Client.message(in: data, id: id) else { throw T3Error.unexpected(method) }
        if let error = message["error"] { throw T3Error.tool(error["message"]?.string ?? "request refused") }
        return message["result"] ?? .null
    }

    /// The JSON-RPC answer in a reply body: plain JSON, or the `data:` lines
    /// of an event stream (MCP servers may answer either way).
    static func message(in data: Data, id: Int) -> JSONValue? {
        if let json = try? JSONDecoder().decode(JSONValue.self, from: data), json["jsonrpc"] != nil { return json }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var found: JSONValue?
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) else { continue }
            if json["id"]?.number == Double(id) { return json }
            if json["result"] != nil || json["error"] != nil { found = json }
        }
        return found
    }

    // MARK: Plumbing

    static func url(_ origin: URL, _ path: String) -> URL {
        var text = origin.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text + path) ?? origin
    }

    private static func postJSON(_ origin: URL, _ path: String, _ body: JSONValue, session: URLSession) async throws -> JSONValue {
        var request = URLRequest(url: url(origin, path))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, status) = try await send(request, session: session)
        guard (200..<300).contains(status), let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw failure(status, data) }
        return json
    }

    private static func failure(_ status: Int, _ data: Data) -> T3Error {
        let json = try? JSONDecoder().decode(JSONValue.self, from: data)
        if let message = json?["error_description"]?.string ?? json?["message"]?.string { return .tool(message) }
        return status == 401 || status == 403 ? .unauthorized : .http(status)
    }

    private static func send(_ request: URLRequest, session: URLSession) async throws -> (Data, Int) {
        let (data, response) = try await sendRaw(request, session: session)
        return (data, response.statusCode)
    }

    private static func sendRaw(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await TimedRequests.data(for: request, on: session)
            guard let http = response as? HTTPURLResponse else { throw T3Error.unexpected("not HTTP") }
            return (data, http)
        } catch let error as T3Error {
            throw error
        } catch {
            throw T3Error.unreachable((error as NSError).localizedDescription)
        }
    }
}

/// Getting a pairing code out of the `t3` command, which is how T3 lets a
/// program on the server's own machine sign in without a person
/// (`t3 auth pairing create`; `t3 thread` works the same way inside).
public enum T3Pairing {
    /// Runs `t3 auth pairing create` for the T3 home and returns the code. It
    /// can do one thing: read threads (`orchestration:read`), within 5 minutes.
    public static func code(command: URL, home: URL, label: String = "Glance", timeout: TimeInterval = 30) throws -> String {
        let process = Process()
        let arguments = ["auth", "pairing", "create", "--scope", "orchestration:read", "--ttl", "5m", "--label", label, "--json", "--base-dir", home.path]
        #if os(Windows)
        if command.pathExtension.lowercased() == "cmd" {
            // npm's shim is a batch file, which only cmd.exe can run.
            let line = ([command.path] + arguments).map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"" }.joined(separator: " ")
            process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"] ?? "C:\\Windows\\System32\\cmd.exe")
            process.arguments = ["/d", "/s", "/c", "\"" + line + "\""]
        } else {
            process.executableURL = command
            process.arguments = arguments
        }
        #else
        process.executableURL = command
        process.arguments = arguments
        #endif
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw T3Error.command("could not run \(command.path): \(error.localizedDescription)")
        }
        final class Said: @unchecked Sendable { var output = Data(), errors = Data() }
        let said = Said()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            said.output = out.fileHandleForReading.readDataToEndOfFile()
            said.errors = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            throw T3Error.command("\(command.lastPathComponent) auth pairing create did not finish in \(Int(timeout)) s")
        }
        let output = said.output, errors = said.errors
        guard process.terminationStatus == 0, let json = try? JSONDecoder().decode(JSONValue.self, from: output),
              let code = json["credential"]?.string, !code.isEmpty
        else {
            let reason = String(data: errors.isEmpty ? output : errors, encoding: .utf8)?
                .split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("at ") }.map(String.init)
            throw T3Error.command("\(command.lastPathComponent) auth pairing create failed" + (reason.map { ": " + ToolSummary.shorten($0, max: 160) } ?? ""))
        }
        return code
    }
}
