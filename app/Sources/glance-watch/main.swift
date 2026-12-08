import Foundation
import GlanceCockpit
import GlanceCore

// glance-watch: watch and drive OpenCode sessions from a terminal, through
// the same engine the cockpit screens use.

let usage = """
    usage: glance-watch [connection] [command] [args]

    connection (default: the local server from its registration file):
      --url URL --password PW   one server (PW also from $OPENCODE_PASSWORD)
      --all                     local server plus every host in hosts.json
      --sample                  the built-in sample data, no network

    commands:
      watch [--raw] [--deltas]  live board and event log (default)
                                --raw prints each event's JSON (for fixtures)
      status                    print the board once and exit
      approve SESSION REQUEST [once|always]
      deny SESSION REQUEST
      answer SESSION FORM KEY=VALUE...   (VALUE a,b for multiselect)
      dismiss SESSION FORM      cancel a question
      prompt SESSION TEXT... [--queue]
      reply SESSION LABEL       send a quick reply by label
      interrupt SESSION
      new --dir DIR [--agent A] [--model P/M] [--title T] [--prompt TEXT] [--host ID]
      new --preset NAME
      command SESSION NAME [ARGS...]
      commands SESSION
      pair URL CODE [--id ID] [--name NAME]   store a remote host in hosts.json
      pair-code                 ask the server for a pairing code
      hosts | presets | replies print the config files
      t3 [--threads] [--config DIR]   what Glance finds of T3 Code (docs/t3.md);
                                without --threads the output names no thread
      sample [--seconds N]      animate the sample board

    SESSION, REQUEST and FORM accept any unique part of an id. A pending
    request or form id can be "-" to pick the session's first one.
    """

// MARK: Arguments

// Declared first: globals in main.swift are initialised in source order.
var keptObservations: [CockpitObservation] = []

var arguments = Array(CommandLine.arguments.dropFirst())

func take(_ flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}

func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("glance-watch: \(message)\n".utf8))
    exit(1)
}

if flag("--help") || flag("-h") {
    print(usage)
    exit(0)
}

let urlArgument = take("--url")
let passwordArgument = take("--password") ?? ProcessInfo.processInfo.environment["OPENCODE_PASSWORD"]
let useAll = flag("--all")
let useSample = flag("--sample")
let command = arguments.isEmpty ? "watch" : arguments.removeFirst()
let config = CockpitConfig.standard()

// MARK: Formatting

let isTTY = isatty(STDOUT_FILENO) != 0
func color(_ code: String, _ text: String) -> String { isTTY ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text }

func sparkline(_ values: [Double]) -> String {
    let bars = Array("▁▂▃▄▅▆▇█")
    let peak = values.max() ?? 0
    guard peak > 0 else { return String(repeating: "▁", count: values.count) }
    return String(values.map { bars[min(bars.count - 1, Int(($0 / peak) * Double(bars.count - 1) + 0.5))] })
}

func money(_ value: Double) -> String { String(format: "$%.2f", value) }

func shortID(_ id: String) -> String { id.count > 14 ? "…" + id.suffix(10) : id }

func statusText(_ status: SessionStatus) -> String {
    let label = status.label.padding(toLength: 9, withPad: " ", startingAt: 0)
    switch status {
    case .needsYou: return color("1;33", label)
    case .running: return color("32", label)
    case .retrying: return color("35", label)
    case .failed: return color("31", label)
    case .done: return color("36", label)
    case .idle: return color("2", label)
    }
}

func board(_ state: CockpitState) -> String {
    var lines: [String] = []
    let hosts = state.hosts.map { host -> String in
        var text = "\(host.id) \(host.connection.label)"
        if let version = host.serverVersion, host.connection.isLive { text += " \(version)" }
        if let detail = host.connection.detail { text += " (\(detail))" }
        return text
    }
    lines.append(color("1", "HOSTS ") + hosts.joined(separator: " | "))
    let burn = state.costBurnPerHour
    lines.append(
        color("1", "ATTENTION \(state.attentionCount)") + "  running \(state.runningCount)  sessions \(state.sessions.count)"
            + "  spent \(money(state.totalCost))  last hour \(money(state.costLastHour))  now \(money(state.costPerHourNow))/h  \(Int(state.tokensPerSecondNow)) tok/s")
    lines.append("cost/h  " + sparkline(Array(burn.suffix(40))) + "   tok/s " + sparkline(Array(state.tokensPerSecond.suffix(40))))
    for session in state.rootSessions.prefix(24) {
        lines += row(session, state: state, indent: "")
        for child in state.children(of: session.ref) { lines += row(child, state: state, indent: "  ↳ ") }
    }
    return lines.joined(separator: "\n")
}

func row(_ session: CockpitSession, state: CockpitState, indent: String) -> [String] {
    let rate = session.currentTokenRate(at: state.now)
    var extras: [String] = []
    if rate >= 1 { extras.append(String(format: "%.0f tok/s", rate)) }
    if let duration = session.runDuration(at: state.now) { extras.append(String(format: "%d:%02d", Int(duration) / 60, Int(duration) % 60)) }
    if session.queuedPrompts > 0 { extras.append("\(session.queuedPrompts) queued") }
    extras.append(money(session.cost))
    var lines = [
        "\(indent)\(statusText(session.status)) \(session.host)/\(session.projectName) \(color("1", session.displayTitle)) "
            + color("2", "[\(shortID(session.ref.id))] " + extras.joined(separator: " ")),
        "\(indent)          \(ToolSummary.shorten(session.activityLine, max: 110))",
    ]
    for permission in session.permissions {
        lines.append("\(indent)          " + color("33", "PERMISSION \(permission.id): \(permission.title.uppercased()) \(permission.detail)  [once|always|reject]"))
    }
    for question in session.questions {
        lines.append("\(indent)          " + color("33", "QUESTION \(question.id): \(question.title)"))
        for field in question.fields {
            let options = (field.options ?? []).map(\.label).joined(separator: " | ")
            lines.append("\(indent)            \(field.key) \(field.header): \(field.prompt)  [\(options)\(field.allowsCustom ? " | …" : "")]\(field.allowsMultiple ? " (multi)" : "")")
        }
    }
    if session.status.isActive || session.needsYou, !session.textTail.isEmpty {
        let tail = session.textTail.replacingOccurrences(of: "\n", with: " ")
        lines.append("\(indent)          " + color("2", "» " + String(tail.suffix(100))))
    }
    return lines
}

func eventLine(_ host: String, _ envelope: EventEnvelope, state: CockpitState) -> String {
    let time = DateFormatter.localizedString(from: envelope.createdDate ?? Date(), dateStyle: .none, timeStyle: .medium)
    var detail = ""
    switch envelope.event {
    case .toolCalled(let p):
        let name = state.sessions[SessionRef(host: host, id: p.sessionID)]?.tool?.name ?? "tool"
        detail = ToolSummary.line(tool: name, input: p.input)
    case .toolInputStarted(let p): detail = p.name ?? ""
    case .textEnded(let p): detail = ToolSummary.shorten((p.text ?? "").replacingOccurrences(of: "\n", with: " "), max: 90)
    case .permissionAsked(let p): detail = "\(p.id) \(p.action) \(p.resources.joined(separator: ", "))"
    case .permissionReplied(let p): detail = "\(p.requestID) \(p.reply ?? "")"
    case .formCreated(let p): detail = "\(p.form.id) \(p.form.fields.map { $0.prompt }.joined(separator: " / "))"
    case .usageUpdated(let p): detail = "\(money(p.cost ?? 0)) \(Int(p.tokens?.total ?? 0)) tok"
    case .executionFailed(let p): detail = p.error?.message ?? ""
    case .retryScheduled(let p): detail = "#\(p.attempt ?? 0) \(p.error?.message ?? "")"
    case .sessionCreated(let p): detail = p.title ?? ""
    case .sessionRenamed(let p): detail = p.title ?? ""
    case .other: detail = color("2", "(ignored)")
    default: break
    }
    let session = envelope.event.sessionID.map(shortID) ?? "-"
    return color("2", time) + " \(host) \(session) " + color("36", envelope.type) + " " + detail
}

// MARK: Store

func makeStore() -> CockpitStore {
    if useSample { return CockpitStore.sample() }
    if let urlArgument {
        guard let url = URL(string: urlArgument), url.host != nil else { fail("bad --url \(urlArgument)") }
        return CockpitStore.single(endpoint: ServerEndpoint(url: url, password: passwordArgument))
    }
    if useAll { return CockpitStore.live(config: config) }
    if OpenCodeDiscovery.discover() == nil {
        fail("no OpenCode server registered (looked in \(OpenCodeDiscovery.registrationFiles().map(\.path).joined(separator: ", "))); pass --url")
    }
    return CockpitStore.live(config: config, includeRemote: false)
}

/// Starts the store and waits until every host has synced (or failed).
func connectedStore(timeout: TimeInterval = 15) async -> CockpitStore {
    let store = makeStore()
    store.start()
    if useSample { return store }
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        let hosts = store.state.hosts
        if hosts.allSatisfy({ $0.connection == .live || $0.connection.detail != nil }) { break }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    for host in store.state.hosts where !host.connection.isLive {
        FileHandle.standardError.write(Data("glance-watch: \(host.id) is \(host.connection.label.lowercased()) \(host.connection.detail ?? "")\n".utf8))
    }
    return store
}

func resolveSession(_ store: CockpitStore, _ needle: String) -> CockpitSession {
    let matches = store.state.sessions.values.filter { $0.ref.id == needle || $0.ref.id.contains(needle) || $0.ref.description == needle }
    if matches.count == 1 { return matches[0] }
    if let exact = matches.first(where: { $0.ref.id == needle }) { return exact }
    fail(matches.isEmpty ? "no session matches \(needle)" : "\(needle) matches \(matches.count) sessions")
}

func run(_ what: String, _ body: () async throws -> Void) async {
    do {
        try await body()
        print("ok: \(what)")
        exit(0)
    } catch {
        let error = CockpitError.from(error)
        fail("\(what) failed: \(error.label.uppercased()) (\(error))")
    }
}

func next(_ name: String) -> String {
    guard !arguments.isEmpty else { fail("missing \(name)\n\n\(usage)") }
    return arguments.removeFirst()
}

// MARK: Commands

switch command {
case "watch":
    let raw = flag("--raw")
    let deltas = flag("--deltas")
    let store = makeStore()
    let output = NSLock()
    if raw {
        store.rawTap = { _, json in
            output.lock()
            print(json)
            fflush(stdout)
            output.unlock()
        }
    } else {
        store.eventTap = { [weak store] host, envelope in
            guard let store else { return }
            if !deltas, envelope.type.hasSuffix(".delta") { return }
            output.lock()
            print(eventLine(host, envelope, state: store.state))
            fflush(stdout)
            output.unlock()
        }
        let lastBoard = LockedBox(Date.distantPast)
        let lastRevision = LockedBox(-1)
        store.observe { state in
            // A board at most every 2 s; the event log in between.
            guard Date().timeIntervalSince(lastBoard.value) >= 2 || lastRevision.value < 0, state.revision != lastRevision.value else { return }
            lastBoard.value = Date()
            lastRevision.value = state.revision
            output.lock()
            print("\n" + board(state) + "\n")
            fflush(stdout)
            output.unlock()
        }.keep()
    }
    store.start()
    if useSample { store.startSampleAnimation() }
    while true { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }

case "status":
    let store = await connectedStore()
    print(board(store.state))
    exit(0)

case "sample":
    let seconds = Double(take("--seconds") ?? "10") ?? 10
    let sample = SampleCockpit()
    var t = 0.0
    while t <= seconds {
        print("\n--- t = \(t) s ---\n" + board(sample.state(at: t)))
        t += max(1, seconds / 5)
    }
    exit(0)

case "approve", "deny":
    let store = await connectedStore()
    let session = resolveSession(store, next("SESSION"))
    let needle = next("REQUEST")
    let decision: PermissionDecision = command == "deny" ? .reject : (arguments.first.flatMap(PermissionDecision.init(rawValue:)) ?? .once)
    guard let permission = session.permissions.first(where: { needle == "-" || $0.id.contains(needle) }) else {
        fail("no pending permission \(needle) on \(session.ref.id) (pending: \(session.permissions.map(\.id)))")
    }
    await run("\(decision.rawValue) \(permission.id)") { try await store.reply(to: permission, decision) }

case "answer", "dismiss":
    let store = await connectedStore()
    let session = resolveSession(store, next("SESSION"))
    let needle = next("FORM")
    guard let question = session.questions.first(where: { needle == "-" || $0.id.contains(needle) }) else {
        fail("no pending question \(needle) on \(session.ref.id) (pending: \(session.questions.map(\.id)))")
    }
    if command == "dismiss" {
        await run("dismiss \(question.id)") { try await store.cancel(question) }
    }
    var answer: [String: JSONValue] = [:]
    for pair in arguments {
        guard let eq = pair.firstIndex(of: "=") else { fail("answers look like KEY=VALUE, got \(pair)") }
        let key = String(pair[..<eq]), value = String(pair[pair.index(after: eq)...])
        let field = question.fields.first { $0.key == key }
        answer[key] = field?.allowsMultiple == true ? .array(value.split(separator: ",").map { .string(String($0)) }) : .string(value)
    }
    if answer.isEmpty, let field = question.fields.first, let option = field.options?.first {
        fail("give answers as KEY=VALUE, e.g. \(field.key)=\(option.value)")
    }
    await run("answer \(question.id)") { try await store.answer(question, answer) }

case "prompt":
    let queue = flag("--queue")
    let store = await connectedStore()
    let session = resolveSession(store, next("SESSION"))
    let text = arguments.joined(separator: " ")
    guard !text.isEmpty else { fail("missing TEXT") }
    await run("prompt \(session.ref.id)") { try await store.send(text, to: session.ref, delivery: queue ? .queue : .steer) }

case "reply":
    let store = await connectedStore()
    let session = resolveSession(store, next("SESSION"))
    let label = arguments.joined(separator: " ").lowercased()
    guard let reply = config.replies.first(where: { $0.label.lowercased() == label || $0.text.lowercased() == label }) else {
        fail("no quick reply \(label); have: \(config.replies.map(\.label).joined(separator: ", "))")
    }
    await run("reply \"\(reply.text)\" to \(session.ref.id)") { try await store.send(reply, to: session.ref) }

case "interrupt":
    let store = await connectedStore()
    let session = resolveSession(store, next("SESSION"))
    await run("interrupt \(session.ref.id)") { try await store.interrupt(session.ref) }

case "new":
    let presetName = take("--preset")
    var preset: Preset
    if let presetName {
        guard let found = config.presets.first(where: { $0.name.lowercased() == presetName.lowercased() }) else {
            fail("no preset \(presetName); have: \(config.presets.map(\.name).joined(separator: ", "))")
        }
        preset = found
    } else {
        guard let directory = take("--dir") else { fail("new needs --dir DIR or --preset NAME") }
        preset = Preset(
            name: take("--title") ?? "New session", host: take("--host") ?? "local", directory: directory,
            agent: take("--agent"), model: take("--model"), prompt: take("--prompt"))
    }
    if urlArgument != nil { preset.host = "local" }
    let store = await connectedStore()
    do {
        let ref = try await store.launch(preset)
        print("ok: created \(ref)")
        exit(0)
    } catch {
        fail("new failed: \(CockpitError.from(error))")
    }

case "command":
    let store = await connectedStore()
    let session = resolveSession(store, next("SESSION"))
    let name = next("NAME")
    await run("/\(name) in \(session.ref.id)") { try await store.runCommand(name, arguments: arguments.joined(separator: " "), in: session.ref) }

case "commands":
    let store = await connectedStore()
    let session = resolveSession(store, next("SESSION"))
    do {
        for command in try await store.commands(for: session.ref) { print("/\(command.name)  \(command.description ?? "")") }
        exit(0)
    } catch {
        fail("commands failed: \(CockpitError.from(error))")
    }

case "pair":
    let url = next("URL")
    let code = next("CODE")
    do {
        let host = try await HostPairing.pair(url: url, code: code, id: take("--id"), name: take("--name"), config: config)
        print("ok: paired \(host.id) at \(host.url), token saved to \(config.hostsFile.path)")
        if let expiry = host.expiresAt { print("token expires \(expiry)") }
        exit(0)
    } catch {
        fail("pairing failed: \(CockpitError.from(error))")
    }

case "pair-code":
    let endpoint: ServerEndpoint
    if let urlArgument, let url = URL(string: urlArgument) {
        endpoint = ServerEndpoint(url: url, password: passwordArgument)
    } else if let service = OpenCodeDiscovery.discover(), let url = URL(string: service.url) {
        endpoint = ServerEndpoint(url: url, password: service.password)
    } else {
        fail("no server; pass --url and --password")
    }
    do {
        let code = try await OpenCodeClient(baseURL: endpoint.url, password: endpoint.password).requestPairingCode()
        print("code \(code.code) (valid \(code.expiresIn) s)")
        print("on the other machine: glance-watch pair \(endpoint.url.absoluteString) \(code.code)")
        exit(0)
    } catch {
        fail("pairing code failed: \(CockpitError.from(error))")
    }

case "hosts":
    print("hosts file: \(config.hostsFile.path)")
    do {
        for host in try config.loadHosts() {
            let expiry = host.expiresAt.map { " expires \($0)" } ?? ""
            print("  \(host.id)  \(host.url)  \(host.password == nil ? "no password" : "password set")\(expiry)\(host.isEnabled ? "" : " (disabled)")")
        }
    } catch { fail("\(error)") }
    exit(0)

case "presets":
    print("presets file: \(config.presetsFile.path)")
    do {
        for preset in try config.loadPresets() {
            print("  \(preset.name)  \(preset.host):\(preset.directory)  \(preset.agent ?? "-")  \(preset.model ?? "-")  \(preset.prompt ?? "")")
        }
    } catch { fail("\(error)") }
    exit(0)

case "replies":
    print("replies file: \(config.repliesFile.path)")
    do {
        for reply in try config.loadReplies() { print("  \(reply.label): \(reply.text) (\(reply.delivery.rawValue))") }
    } catch { fail("\(error)") }
    exit(0)

case "t3":
    // What Glance finds of T3 Code, and why a board shows no threads of it.
    var options = T3Source.Options()
    if let directory = take("--config") { options.configDirectory = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath) }
    for line in await T3Report.lines(options: options, threads: flag("--threads")) { print(line) }
    exit(0)

default:
    fail("unknown command \(command)\n\n\(usage)")
}

// MARK: Helpers

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

extension CockpitObservation {
    func keep() { keptObservations.append(self) }
}
