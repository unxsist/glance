import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceControl

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// glancectl make: describe a page, and your own coding agent (Claude Code
// or Codex) writes it as a widget; Glance checks it, shows it on the board
// while it works, and installs it once you say so. See docs/make.md.

let makeUsage = [
    "  make \"DESCRIPTION\" [--agent claude|codex] [--model M] [--yes] [--no-wait]",
    "                                       have your coding agent make a page; asks before installing it",
    "  make change NAME \"WHAT TO CHANGE\"    change a page made earlier (same options)",
    "  make status [JOB] | list | agents    jobs, made pages, installed agents",
    "  make show JOB [--out DIR]            save the job's pictures and code",
    "  make approve JOB [--accept-risks] | discard JOB | cancel JOB",
].joined(separator: "\n")

private func err(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

private let jobFlag = ManagedFlag()
private final class ManagedFlag: @unchecked Sendable {
    var job: String?
    var cancelling = false
}

func makeCommand() {
    let sub = args.first ?? "help"
    switch sub {
    case "help", "--help", "-h":
        print(makeUsage)
    case "status":
        args.removeFirst()
        let id = optionalPositional()
        let json = flag("--json")
        finishArgs()
        if let id {
            let job = call("GET", "/v1/make/jobs/\(ControlClient.escape(id))")
            if json { print(job.serialized()) } else { printJob(job) }
        } else {
            let all = call("GET", "/v1/make")
            if json { print((all["jobs"] ?? .array([])).serialized()); return }
            let jobs = all["jobs"]?.array ?? []
            if jobs.isEmpty { print("no jobs") }
            for j in jobs {
                print("\(j["id"]?.string ?? "?")  \(pad(j["status"]?.string ?? "", 10)) \(j["stageLabel"]?.string ?? "")  \"\(j["prompt"]?.string ?? "")\"")
            }
        }
    case "list":
        args.removeFirst()
        finishArgs()
        let widgets = call("GET", "/v1/make/widgets")["widgets"]?.array ?? []
        if widgets.isEmpty { print("no made pages yet") }
        for w in widgets {
            let asks = w["requests"]?.array?.compactMap(\.string) ?? []
            print("\(pad(w["name"]?.string ?? "?", 24)) \(w["file"]?.string ?? "")  \"\(asks.first ?? "")\"" + (asks.count > 1 ? " (+\(asks.count - 1) change\(asks.count > 2 ? "s" : ""))" : ""))
        }
    case "agents":
        args.removeFirst()
        finishArgs()
        let all = call("GET", "/v1/make")
        for a in all["agents"]?.array ?? [] {
            let installed = a["installed"]?.bool == true
            print("\(pad(a["kind"]?.string ?? "", 7)) \(installed ? (a["version"]?.string ?? "installed") : "not found")" + (installed ? "  \(a["path"]?.string ?? "")" : ""))
        }
        let s = all["settings"]
        print("chosen: \(all["agent"]?.string ?? "none")  model: \(s?["model"]?.string ?? all["defaultModel"]?.string ?? "the agent's default")  attempts: \(s?["maxAttempts"]?.int ?? 3)  minutes: \(s?["minutes"]?.double ?? 12)")
        print(all["sandbox"]?.string ?? "")
    case "show":
        args.removeFirst()
        let id = positional("JOB")
        let out = URL(fileURLWithPath: option("--out") ?? "glance-make-\(id)")
        finishArgs()
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for theme in ["neon", "amber", "matrix"] {
            let reply = (try? client().raw("GET", "/v1/make/jobs/\(ControlClient.escape(id))/picture?theme=\(theme)"))
            if let reply, reply.status == 200 {
                let url = out.appendingPathComponent("\(theme).png")
                try? reply.body.write(to: url)
                print(url.path)
            }
        }
        let source = call("GET", "/v1/make/jobs/\(ControlClient.escape(id))/source")
        if let text = source["text"]?.string, let name = source["file"]?.string {
            let url = out.appendingPathComponent(name)
            try? Data(text.utf8).write(to: url)
            print(url.path)
        }
    case "approve", "install":
        args.removeFirst()
        let id = positional("JOB")
        let risks = flag("--accept-risks")
        finishArgs()
        let job = call("POST", "/v1/make/jobs/\(ControlClient.escape(id))/approve", .object([("acceptRisks", .bool(risks)), ("by", .string("glancectl"))]))
        print("installed as \(job["page"]?.string ?? job["installed"]?.string ?? "?")")
    case "discard", "cancel":
        args.removeFirst()
        let id = positional("JOB")
        finishArgs()
        let job = call("POST", "/v1/make/jobs/\(ControlClient.escape(id))/\(sub)")
        print(job["status"]?.string ?? sub)
    default:
        var refine: String?
        if sub == "change" || sub == "refine" {
            args.removeFirst()
            refine = positional("NAME")
        }
        startMaking(refine: refine)
    }
}

private func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }

private func startMaking(refine: String?) {
    let agent = option("--agent"), model = option("--model")
    let yes = flag("--yes"), noWait = flag("--no-wait"), json = flag("--json")
    var words: [String] = []
    while let w = optionalPositional() { words.append(w) }
    finishArgs()
    let prompt = words.joined(separator: " ")
    guard !prompt.isEmpty else { fail("describe the page, e.g. glancectl make \"my open pull requests and their checks\"") }
    let job = call("POST", "/v1/make", .object([
        ("prompt", .string(prompt)), ("refine", refine.map { .string($0) }), ("agent", agent.map { .string($0) }),
        ("model", model.map { .string($0) }), ("board", boardOption.map { .string($0) }), ("origin", .string("glancectl")),
    ]))
    guard let id = job["id"]?.string else { fail("no job id in the reply") }
    if noWait {
        print(id)
        return
    }
    err("making \(id) with \(job["agentName"]?.string ?? "your agent")\(job["model"]?.string.map { " (\($0))" } ?? ""); Ctrl-C cancels")
    jobFlag.job = id
    // Ctrl-C cancels the paid run instead of leaving it going; twice quits.
    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    interrupt.setEventHandler {
        if jobFlag.cancelling { exit(130) }
        jobFlag.cancelling = true
        err("\ncancelling...")
        if let id = jobFlag.job { _ = try? client().call("POST", "/v1/make/jobs/\(id)/cancel") }
    }
    interrupt.resume()
    var version = 0
    var printed = Set<String>()
    var last = job
    while true {
        let j = call("GET", "/v1/make/jobs/\(id)?wait=25&since=\(version)&lines=20", timeout: 40)
        version = j["version"]?.int ?? version
        last = j
        for a in j["activity"]?.array ?? [] {
            guard let text = a["text"]?.string, printed.insert("\(a["at"]?.double ?? 0)|\(text)").inserted else { continue }
            err("  \(a["kind"]?.string == "problem" ? "!" : "·") \(text.prefix(110))")
        }
        if j["status"]?.string != "working" { break }
    }
    if json { print(last.serialized()) }
    let status = last["status"]?.string ?? ""
    switch status {
    case "ready":
        printJob(last)
        var install = yes
        if !yes, isatty(0) != 0 {
            while true {
                err("Install it? [y]es, [n]o (keep it for the studio), [d]iscard, [s]how the code: ")
                let answer = (readLine() ?? "n").lowercased().prefix(1)
                if answer == "s" {
                    print(call("GET", "/v1/make/jobs/\(id)/source")["text"]?.string ?? "")
                    continue
                }
                if answer == "d" { _ = call("POST", "/v1/make/jobs/\(id)/discard"); err("discarded"); exit(0) }
                install = answer == "y"
                break
            }
        }
        if install {
            let care = last["trust"]?["needsCare"]?.bool == true
            if care && !yes { err("this page does something that needs care; read the code, then: glancectl make approve \(id) --accept-risks"); exit(5) }
            let done = call("POST", "/v1/make/jobs/\(id)/approve", .object([("acceptRisks", .bool(care && yes)), ("by", .string("glancectl"))]))
            print("installed as \(done["page"]?.string ?? "?")")
        } else {
            print("ready, not installed: glancectl make approve \(id)  (or look at it in the studio)")
        }
    case "failed":
        err("could not make it: \(last["message"]?.string ?? "")")
        exit(2)
    case "declined":
        err("cannot be done here: \(last["message"]?.string ?? "")")
        exit(3)
    case "cancelled":
        err("cancelled")
        exit(130)
    default:
        err(status)
        exit(1)
    }
}


private func printJob(_ j: JSONValue) {
    print("\(j["id"]?.string ?? "")  \(j["status"]?.string ?? "")  \(j["stageLabel"]?.string ?? "")")
    print("  asked:   \"\(j["prompt"]?.string ?? "")\"")
    if let name = j["name"]?.string { print("  page:    widget:\(name)  (\(j["manifest"]?["title"]?.string ?? name))") }
    if let summary = j["manifest"]?["summary"]?.string { print("  shows:   \(summary)") }
    let cost = j["costUSD"]?.double.map { String(format: "$%.3f", $0) } ?? (j["tokens"].map { "\($0["input"]?.int ?? 0) in / \($0["output"]?.int ?? 0) out tokens" } ?? "")
    print("  took:    \(j["elapsed"]?.int ?? 0) s, attempt \(j["attempt"]?.int ?? 1) of \(j["maxAttempts"]?.int ?? 3)\(cost.isEmpty ? "" : ", " + cost)")
    for line in j["trust"]?["summary"]?.array?.compactMap(\.string) ?? [] { print("  does:    \(line)") }
    for p in j["check"]?["problems"]?.array ?? [] where p["severity"]?.string != "note" {
        print("  check:   \(p["severity"]?.string ?? ""): \(p["message"]?.string ?? "")")
    }
    if let message = j["message"]?.string, j["status"]?.string != "ready" { print("  why:     \(message)") }
}
