import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceRuntime

/// Making a page: the brief, the agent command lines and their output, the
/// check, the attempt loop (with a fake agent failing every way it can),
/// cancelling, approving, storage and the HTTP API.
final class MakeTests: XCTestCase {
    var dir: URL!
    var widgets: URL!

    override func setUp() {
        dir = temporaryDirectory("glance-make")
        widgets = dir.appendingPathComponent("widgets")
        try? FileManager.default.createDirectory(at: widgets, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Widgets the fake agent writes

    static let good = """
        #!/bin/sh
        # glance: interval=60 title="Answer"
        echo '[{"op":"background"},{"op":"header","title":"ANSWER"},{"op":"text","text":"42","x":160,"y":80,"font":"displayLarge","color":"accent","align":"center"},{"op":"text","text":"THE ANSWER","x":160,"y":150,"font":"label","color":"dim","align":"center"}]'
        """
    func testProvenanceGoesRightUnderTheHeader() {
        let job = Self.job(dir)
        let source = "// glance: title=\"Machine\"\n//\n// This computer at a glance: CPU.\nimport os from \"node:os\";\n"
        let out = MakeStore.withProvenance(source, fileName: "machine.ts", job: job, name: "machine", earlier: [])
        let lines = out.components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "// made: \"x\"")
        XCTAssertEqual(lines[3], "//")
        XCTAssertEqual(MakeStore.withProvenance(out, fileName: "machine.ts", job: job, name: "machine", earlier: []), out, "applied twice, the same")
    }

    static let blank = """
        #!/bin/sh
        # glance: interval=60
        echo '[{"op":"background"}]'
        """
    static let crash = """
        #!/bin/sh
        # glance: interval=60
        echo "TypeError: cannot read properties of undefined" >&2
        exit 3
        """
    /// Random noise at pixel level: far over the link budget.
    static let heavy = #"""
        #!/bin/sh
        # glance: interval=60
        awk 'BEGIN { srand(7); chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"; printf "[{\"op\":\"pixels\",\"x\":0,\"y\":0,\"scale\":1,\"palette\":{"; for (i = 1; i <= 62; i++) printf "%s\"%s\":\"#%06x\"", (i > 1 ? "," : ""), substr(chars, i, 1), int(rand() * 16777215); printf "},\"rows\":["; for (y = 0; y < 240; y++) { printf "%s\"", (y ? "," : ""); for (x = 0; x < 320; x++) printf "%s", substr(chars, int(rand() * 62) + 1, 1); printf "\"" }; print "]}]" }'
        """#
    static let silent = """
        #!/bin/sh
        # glance: interval=60 timeout=2
        sleep 30
        """
    static let overlapping = """
        #!/bin/sh
        # glance: interval=60
        echo '[{"op":"background"},{"op":"header","title":"OVERLAP"},{"op":"text","text":"FIRST LINE HERE","x":20,"y":100,"font":"display","color":"text"},{"op":"text","text":"SECOND LINE","x":30,"y":110,"font":"display","color":"accent"}]'
        """

    func write(_ text: String, _ name: String, in folder: URL) {
        let url = folder.appendingPathComponent(name)
        try? Data(text.utf8).write(to: url)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func checkOptions() -> WidgetCheck.Options {
        var o = WidgetCheck.Options()
        o.sandbox = .none
        o.timeLimit = 12
        o.observe = 1
        return o
    }

    // MARK: Brief

    func testBriefFolderHasEverythingTheAgentNeeds() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let job = dir.appendingPathComponent("job")
        var request = MakeBrief.Request(text: "my open pull requests")
        request.history = []
        try MakeBrief.prepare(job, request: request, machine: Self.machine, glanced: URL(fileURLWithPath: "/usr/local/bin/glanced"))
        let fm = FileManager.default
        for path in ["BRIEF.md", "glance.ts", "try", "preview", "reference/widgets.md", "reference/draw-commands.md", "reference/glance.ts"] {
            XCTAssertTrue(fm.fileExists(atPath: job.appendingPathComponent(path).path), path)
        }
        XCTAssertTrue(fm.isExecutableFile(atPath: job.appendingPathComponent("try").path))
        XCTAssertTrue(fm.isExecutableFile(atPath: job.appendingPathComponent("preview").path))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: job.appendingPathComponent("reference/examples").path).isEmpty)
        let brief = try String(contentsOf: job.appendingPathComponent("BRIEF.md"), encoding: .utf8)
        XCTAssertTrue(brief.hasPrefix(MakeEmbedded.brief.prefix(200)))
        XCTAssertTrue(brief.contains("my open pull requests"))
        XCTAssertTrue(brief.contains("gh"), "machine facts are in the brief")
        let tryScript = try String(contentsOf: job.appendingPathComponent("try"), encoding: .utf8)
        XCTAssertTrue(tryScript.contains("/usr/local/bin/glanced"))
        XCTAssertTrue(tryScript.contains("sandbox-run"))
        // The first prompt carries the rules a small model skims past in the brief.
        let prompt = MakeBrief.prompt(request)
        XCTAssertTrue(prompt.contains("my open pull requests"))
        XCTAssertTrue(prompt.contains("./try"))
        XCTAssertTrue(prompt.contains("./preview"))

        #endif

    }

    func testChangingAPageWritesItsSourceAndHistory() throws {
        let job = dir.appendingPathComponent("job")
        let request = MakeBrief.Request(text: "bigger text", history: ["the answer"], currentSource: Self.good, currentFileName: "answer.sh",
                                        currentManifest: #"{"feasible": true, "name": "answer"}"#)
        try MakeBrief.prepare(job, request: request, machine: Self.machine, glanced: URL(fileURLWithPath: "/bin/true"))
        XCTAssertEqual(try String(contentsOf: job.appendingPathComponent("widget.sh"), encoding: .utf8), Self.good)
        XCTAssertNotNil(MakeStore.readManifest(job))
        let brief = try String(contentsOf: job.appendingPathComponent("BRIEF.md"), encoding: .utf8)
        XCTAssertTrue(brief.contains("bigger text"))
        XCTAssertTrue(brief.contains("the answer"))
        XCTAssertTrue(MakeBrief.prompt(request).hasPrefix("Change"))
    }

    /// The embedded copies must match the files they come from
    /// (`scripts/embed-make.py` regenerates them).
    func assertSame(_ a: String, _ b: String, _ what: String) {
        guard a != b else { return }
        let x = Array(a.utf8), y = Array(b.utf8)
        let i = (0..<min(x.count, y.count)).first { x[$0] != y[$0] } ?? min(x.count, y.count)
        let context = { (s: [UInt8]) in String(decoding: s[max(0, i - 40)..<min(s.count, i + 40)], as: UTF8.self) }
        XCTFail("\(what) differs at byte \(i) (sizes \(x.count), \(y.count)): embedded …\(context(x))… file …\(context(y))…; run scripts/embed-make.py")
    }

    func testEmbeddedBriefMatchesTheDocs() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let brief = try String(contentsOf: repo.appendingPathComponent("docs/widget-brief.md"), encoding: .utf8)
        assertSame(MakeEmbedded.brief, brief, "docs/widget-brief.md")
        let helper = try String(contentsOf: repo.appendingPathComponent("widgets/glance.ts"), encoding: .utf8)
        assertSame(MakeEmbedded.helper, helper, "widgets/glance.ts")
        let widgetsDoc = try String(contentsOf: repo.appendingPathComponent("docs/widgets.md"), encoding: .utf8)
        assertSame(MakeEmbedded.widgets, widgetsDoc, "docs/widgets.md")

        #endif

    }

    // MARK: Command lines

    func testClaudeCommandLineConfinesTheAgent() {
        let request = MakeAgentRequest(directory: dir, prompt: "Make a Glance page", model: "haiku", budgetUSD: 2)
        let args = MakeAgentCLI.arguments(.claude, request)
        XCTAssertEqual(Array(args.prefix(2)), ["-p", "Make a Glance page"])
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        XCTAssertEqual(value("--output-format"), "stream-json")
        XCTAssertTrue(args.contains("--verbose"))
        XCTAssertTrue(args.contains("--restricted"))
        XCTAssertTrue(args.contains("--strict-mcp-config"))
        XCTAssertEqual(value("--permission-mode"), "dontAsk")
        XCTAssertEqual(value("--tools"), "Read,Write,Edit,Glob,Grep,Bash")
        XCTAssertEqual(value("--allowedTools"), "Read,Write,Edit,Glob,Grep,Bash(./try *),Bash(./preview),Bash(./preview *)")
        XCTAssertEqual(value("--model"), "haiku")
        XCTAssertEqual(value("--max-budget-usd"), "2.00")
        XCTAssertNil(value("--resume"))
        XCTAssertFalse(args.contains("--dangerously-skip-permissions"))

        var again = request
        again.resume = "d38ef6d5"
        again.model = nil
        let resumed = MakeAgentCLI.arguments(.claude, again, defaultModel: "sonnet")
        XCTAssertEqual(resumed.firstIndex(of: "--resume").map { resumed[$0 + 1] }, "d38ef6d5")
        XCTAssertEqual(resumed.firstIndex(of: "--model").map { resumed[$0 + 1] }, "sonnet", "the user's own model setting")
        XCTAssertEqual(MakeAgentCLI.environment(.claude)["GLANCE_HOOK_DISABLE"], "1", "the cockpit hooks stand aside")
    }

    func testCodexCommandLineUsesItsWorkspaceSandbox() {
        let request = MakeAgentRequest(directory: dir, prompt: "Make a Glance page", model: "gpt-6-luna")
        let args = MakeAgentCLI.arguments(.codex, request)
        XCTAssertEqual(args.first, "exec")
        XCTAssertEqual(args.last, "Make a Glance page")
        XCTAssertTrue(args.contains("--json"))
        XCTAssertTrue(args.contains("--skip-git-repo-check"))
        XCTAssertEqual(args.firstIndex(of: "-C").map { args[$0 + 1] }, dir.path)
        XCTAssertTrue(args.contains("sandbox_mode=\"workspace-write\""))
        XCTAssertTrue(args.contains("sandbox_workspace_write.network_access=true"))
        XCTAssertTrue(args.contains("approval_policy=\"never\""))
        XCTAssertEqual(args.firstIndex(of: "-m").map { args[$0 + 1] }, "gpt-6-luna")
        XCTAssertFalse(args.contains { $0.contains("danger") })

        var again = request
        again.resume = "01a25355"
        let resumed = MakeAgentCLI.arguments(.codex, again)
        XCTAssertEqual(Array(resumed.prefix(2)), ["exec", "resume"])
        XCTAssertFalse(resumed.contains("-C"), "exec resume has no -C; the driver runs it in the job folder")
        XCTAssertEqual(Array(resumed.suffix(2)), ["01a25355", "Make a Glance page"])
    }

    func testUserModelIsReadFromTheirSettingsOnly() throws {
        let home = dir.appendingPathComponent("claude-config")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(#"{"model": "opus", "permissions": {}}"#.utf8).write(to: home.appendingPathComponent("settings.json"))
        XCTAssertEqual(MakeAgentCLI.claudeUserModel(environment: ["CLAUDE_CONFIG_DIR": home.path]), "opus")
        XCTAssertNil(MakeAgentCLI.claudeUserModel(environment: ["CLAUDE_CONFIG_DIR": home.path, "ANTHROPIC_MODEL": "x"]),
                     "an environment override already applies by itself")
    }

    // MARK: Reading the agents' output

    func testClaudeStreamBecomesProgress() {
        let job = Self.job(dir)
        var outcome: MakeAgentOutcome?
        var events: [MakeAgentEvent] = []
        for line in MakeFixtures.claude {
            let (e, o) = MakeAgentCLI.parse(.claude, line: line)
            events += e
            if let o { outcome = o }
            job.update { j in e.forEach(j.apply) }
        }
        XCTAssertEqual(events.first, .session("d38ef6d5-e40b-46de-9816-7c228c2da6e5"))
        XCTAssertTrue(events.contains(.read("/work/job/BRIEF.md")))
        XCTAssertTrue(events.contains { if case .wrote(let p) = $0 { return p.hasSuffix("widget.ts") } else { return false } })
        XCTAssertTrue(events.contains { if case .ran(let c) = $0 { return c.hasPrefix("./preview") } else { return false } })
        let o = try! XCTUnwrap(outcome)
        XCTAssertFalse(o.isError)
        XCTAssertEqual(o.costUSD ?? 0, 0.0154, accuracy: 0.0001)
        XCTAssertEqual(o.turns, 19)
        XCTAssertEqual(o.session, "d38ef6d5-e40b-46de-9816-7c228c2da6e5")
        job.read { j in
            XCTAssertEqual(j.drafts, 4, "four ./preview runs")
            XCTAssertEqual(j.widgetFileName, "widget.ts")
            XCTAssertTrue(j.reached.isSuperset(of: [.reading, .writing, .previewing]))
            XCTAssertGreaterThan(j.progress, 0.6)
            XCTAssertEqual(j.session, "d38ef6d5-e40b-46de-9816-7c228c2da6e5")
        }
    }

    func testCodexStreamBecomesProgress() {
        let job = Self.job(dir, agent: .codex)
        var events: [MakeAgentEvent] = []
        var outcome: MakeAgentOutcome?
        for line in MakeFixtures.codex {
            let (e, o) = MakeAgentCLI.parse(.codex, line: line)
            events += e
            if let o { outcome = o }
            job.update { j in e.forEach(j.apply) }
        }
        XCTAssertEqual(events.first, .session("01a25355-ee9d-7943-beda-6e86432b7703"))
        XCTAssertTrue(events.contains { if case .tokens(let i, _) = $0 { return i > 0 } else { return false } })
        XCTAssertNil(outcome?.costUSD, "Codex reports tokens, not dollars")
        job.read { j in
            XCTAssertEqual(j.widgetFileName, "widget.ts", "the heredoc counts as writing it")
            XCTAssertGreaterThanOrEqual(j.drafts, 1)
            XCTAssertTrue(j.reached.contains(.exploring))
            XCTAssertGreaterThan(j.inputTokens, 0)
            XCTAssertTrue(j.activity.contains { $0.text == "Reading BRIEF.md" })
        }
    }

    func testShellCommandsAreSplitAndClassified() {
        XCTAssertEqual(MakeJob.commandParts("cat BRIEF.md && ./try git status | head -3; ./preview"), ["cat BRIEF.md", "./try git status", "head -3", "./preview"])
        XCTAssertEqual(MakeJob.commandParts("echo 'a && b' && ls"), ["echo 'a && b'", "ls"])
        XCTAssertEqual(MakeJob.commandParts("cat > widget.ts <<'EOF'\nconst a = 1 && 2;\nEOF\n./preview"), ["cat > widget.ts <<'EOF'", "./preview"])
        XCTAssertEqual(MakeJob.writeTarget("cat > widget.ts <<'EOF'"), "widget.ts")
        XCTAssertEqual(MakeJob.writeTarget("tee manifest.json"), "manifest.json")
        XCTAssertNil(MakeJob.writeTarget("./try curl -s https://x > /dev/null"))
        XCTAssertEqual(MakeAgentCLI.unwrapShell("/usr/bin/bash -lc \"./try gh pr list\""), "./try gh pr list")
    }

    func testAgentFailuresAreExplainedPlainly() {
        XCTAssertTrue(MakeAgentCLI.explain(.claude, stderr: ["Invalid API key · Please run /login"], exitCode: 1).lowercased().contains("sign"))
        XCTAssertTrue(PageMaker.isFatal("Claude Code is not signed in. Run claude and log in."))
        XCTAssertFalse(PageMaker.isFatal("the check still found: blank"))
    }

    // MARK: The check

    func testCheckPassesAGoodWidgetAndRendersEveryTheme() {
        write(Self.good, "answer.sh", in: dir)
        let report = WidgetCheck.run(dir.appendingPathComponent("answer.sh"), options: checkOptions())
        XCTAssertTrue(report.passed, report.text(pictures: []))
        XCTAssertEqual(report.renders.map(\.0), ["neon", "amber", "matrix"])
        XCTAssertLessThan(report.fullFrameBytes ?? .max, WidgetCheck.budgetBytes)
        XCTAssertNotNil(report.firstFrame)
    }

    func testCheckCatchesEachWayAWidgetFails() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let cases: [(String, String)] = [(Self.blank, "blank"), (Self.crash, "crash"), (Self.heavy, "budget"), (Self.silent, "timeout"), (Self.overlapping, "overlap")]
        for (source, code) in cases {
            let name = "w-\(code).sh"
            write(source, name, in: dir)
            let report = WidgetCheck.run(dir.appendingPathComponent(name), options: checkOptions())
            XCTAssertFalse(report.passed, code)
            XCTAssertTrue(report.errors.contains { $0.code == code }, "\(code): \(report.problems.map(\.code))")
        }

        #endif

    }

    /// With bubblewrap here, a checked widget in a folder under /tmp still
    /// runs (its folder stays visible) and cannot write outside its state.
    func testSandboxedCheckSeesItsFolderButWritesOnlyItsState() throws {
        let sandbox = WidgetSandbox.detect(environment: ProcessInfo.processInfo.environment)
        try XCTSkipIf(sandbox.kind == .none, "no sandbox on this machine")
        // macOS's profile lets widgets write temporary folders (/var/folders),
        // where `dir` is; the build folder is outside everything it allows.
        #if os(macOS)
        let outside = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../.build/sandbox-outside-\(getpid()).txt").standardized
        defer { try? FileManager.default.removeItem(at: outside) }
        #else
        let outside = dir.appendingPathComponent("outside.txt")
        #endif
        write("""
            #!/bin/sh
            # glance: interval=60
            echo hi > "$GLANCE_STATE_DIR/ok" && echo hi > \(outside.path) 2>/dev/null
            if [ -f "$GLANCE_STATE_DIR/ok" ]; then w=WRITES; else w=NOSTATE; fi
            echo "[{\\"op\\":\\"background\\"},{\\"op\\":\\"header\\",\\"title\\":\\"SANDBOX\\"},{\\"op\\":\\"text\\",\\"text\\":\\"$w\\",\\"x\\":160,\\"y\\":100,\\"font\\":\\"display\\",\\"align\\":\\"center\\"}]"
            """, "box.sh", in: dir)
        var o = checkOptions()
        o.sandbox = sandbox
        let report = WidgetCheck.run(dir.appendingPathComponent("box.sh"), options: o)
        XCTAssertTrue(report.passed, report.text(pictures: []))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path), "the sandbox stopped a write outside")
    }

    func testLintFindsClippingAndMissingGlyphs() throws {
        let program = DrawProgram.parse(try JSONValue.parse(#"[{"op":"background"},{"op":"text","text":"far right edge text","x":300,"y":100,"font":"display"},{"op":"text","text":"abc","x":20,"y":160,"font":"numeral"}]"#))
        let codes = WidgetLint.check(program, fonts: RenderContext().fonts).map(\.code)
        XCTAssertTrue(codes.contains("clipped"), "\(codes)")
        XCTAssertTrue(codes.contains("glyphs"), "\(codes)")
    }

    // MARK: The attempt loop

    /// An agent that does whatever the test says, attempt by attempt.
    final class FakeAgent: MakeAgentDriver, @unchecked Sendable {
        let steps: [(MakeAgentRequest, @escaping (MakeAgentEvent) -> Void, () -> Bool) -> MakeAgentOutcome]
        let lock = NSLock()
        var requests: [MakeAgentRequest] = []
        init(_ steps: [(MakeAgentRequest, @escaping (MakeAgentEvent) -> Void, () -> Bool) -> MakeAgentOutcome]) { self.steps = steps }
        func run(_ request: MakeAgentRequest, kind: MakeAgentKind, events: @escaping (MakeAgentEvent) -> Void, shouldStop: @escaping () -> Bool) -> MakeAgentOutcome {
            let n = lock.locked { () -> Int in requests.append(request); return requests.count - 1 }
            return steps[min(n, steps.count - 1)](request, events, shouldStop)
        }
    }

    func writes(_ source: String, name: String = "widget.sh", manifest: String? = #"{"feasible": true, "name": "answer", "title": "Answer", "summary": "The answer."}"#, cost: Double = 0.01) -> (MakeAgentRequest, @escaping (MakeAgentEvent) -> Void, () -> Bool) -> MakeAgentOutcome {
        { request, events, _ in
            events(.session("s-1"))
            events(.read(request.directory.appendingPathComponent("BRIEF.md").path))
            try? Data(source.utf8).write(to: request.directory.appendingPathComponent(name))
            events(.wrote(name))
            if let manifest { try? Data(manifest.utf8).write(to: request.directory.appendingPathComponent("manifest.json")) }
            var o = MakeAgentOutcome()
            o.session = "s-1"
            o.costUSD = cost
            return o
        }
    }

    func maker(_ agent: FakeAgent, attempts: Int = 3, minutes: Double = 5) throws -> PageMaker {
        var o = PageMaker.Options(stateDirectory: dir.appendingPathComponent("state"), settingsURL: dir.appendingPathComponent("make.json"),
                                  glanced: URL(fileURLWithPath: "/bin/true"), driver: agent)
        o.agents = [MakeAgentInfo(kind: .claude, path: "/usr/bin/claude", version: "test"), MakeAgentInfo(kind: .codex, path: nil, version: nil)]
        o.machine = { Self.machine }
        o.check = checkOptions()
        let folder = widgets!
        let m = PageMaker(options: o, host: PageMaker.Host(widgetFolder: { folder }))
        try m.updateSettings { $0.maxAttempts = attempts; $0.minutes = minutes }
        return m
    }

    func finish(_ job: MakeJob, timeout: Double = 60) -> MakeStatus {
        XCTAssertTrue(eventually(timeout: timeout) { job.read { $0.status != .working } }, "job did not finish")
        return job.read { $0.status }
    }

    func testAGoodPageIsReadyAfterOneAttempt() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let agent = FakeAgent([writes(Self.good)])
        let m = try maker(agent)
        let job = try m.start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(job), .ready)
        job.read { j in
            XCTAssertEqual(j.attempt, 1)
            XCTAssertEqual(j.plannedName, "answer")
            XCTAssertEqual(j.costUSD ?? 0, 0.01, accuracy: 1e-9)
            XCTAssertEqual(j.progress, 1)
            XCTAssertNotNil(j.trust)
            XCTAssertTrue(j.finalSource!.contains("# made: \"the answer\""))
        }
        XCTAssertEqual(agent.requests.count, 1)
        XCTAssertNil(agent.requests[0].resume)
        XCTAssertNotNil(m.picture(job.id, theme: "amber", draft: false), "the checked render is kept")
        XCTAssertNil(m.active)

        #endif

    }

    func testMissingFileIsFedBackAndTheNextAttemptResumes() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let agent = FakeAgent([{ _, _, _ in var o = MakeAgentOutcome(); o.session = "s-1"; return o }, writes(Self.good)])
        let job = try maker(agent).start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(job), .ready)
        XCTAssertEqual(agent.requests.count, 2)
        XCTAssertEqual(agent.requests[1].resume, "s-1", "the agent keeps its context")
        XCTAssertTrue(agent.requests[1].prompt.contains("no widget.ts"))

        #endif

    }

    func testCheckFailuresAreFedBackUntilFixed() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let agent = FakeAgent([writes(Self.blank), writes(Self.crash), writes(Self.good)])
        let job = try maker(agent).start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(job), .ready)
        XCTAssertEqual(agent.requests.count, 3)
        XCTAssertTrue(agent.requests[1].prompt.contains("empty"), agent.requests[1].prompt)
        XCTAssertTrue(agent.requests[2].prompt.contains("TypeError"), agent.requests[2].prompt)
        XCTAssertEqual(job.read { $0.reports.count }, 3)

        #endif

    }

    func testEachFailureEndsInAPlainMessageAfterTheLastAttempt() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        for (source, words) in [(Self.crash, "TypeError"), (Self.blank, "empty"), (Self.heavy, "45 KB")] {
            let agent = FakeAgent([writes(source)])
            let job = try maker(agent, attempts: 2).start(MakeRequest(prompt: "the answer"))
            XCTAssertEqual(finish(job), .failed)
            XCTAssertEqual(agent.requests.count, 2)
            let message = job.read { $0.message } ?? ""
            XCTAssertTrue(message.hasPrefix("After 2 attempts"), message)
            XCTAssertTrue(message.contains(words), message)
            try? FileManager.default.removeItem(at: dir.appendingPathComponent("state"))
        }

        #endif

    }

    func testAnAgentThatNeverFinishesIsStoppedAtTheTimeLimit() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let stopped = Locked(false)
        let agent = FakeAgent([{ _, _, shouldStop in
            while !shouldStop() { Thread.sleep(forTimeInterval: 0.05) }
            stopped.mutate { $0 = true }
            return MakeAgentOutcome()
        }])
        let job = try maker(agent, minutes: 0.03).start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(job, timeout: 20), .failed)
        XCTAssertTrue(stopped.current)
        XCTAssertTrue(job.read { $0.message ?? "" }.contains("took longer"), job.read { $0.message ?? "" })
        XCTAssertEqual(agent.requests.count, 1, "no further attempts after the time is up")

        #endif

    }

    func testCancellingStopsTheAgent() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let running = Locked(false)
        let agent = FakeAgent([{ _, _, shouldStop in
            running.mutate { $0 = true }
            while !shouldStop() { Thread.sleep(forTimeInterval: 0.02) }
            return MakeAgentOutcome()
        }])
        let m = try maker(agent)
        let job = try m.start(MakeRequest(prompt: "the answer"))
        XCTAssertTrue(eventually { running.current })
        XCTAssertThrowsError(try m.start(MakeRequest(prompt: "another")), "one page at a time")
        try m.cancel(job.id)
        XCTAssertEqual(finish(job), .cancelled)
        XCTAssertThrowsError(try m.approve(job.id, by: "test"))
        try m.discard(job.id)
        XCTAssertNil(m.job(job.id))

        #endif

    }

    func testAnInfeasiblePageIsDeclinedWithTheAgentsReason() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let agent = FakeAgent([{ request, _, _ in
            try? Data(#"{"feasible": false, "reason": "Your bank has no API this machine can reach without your credentials."}"#.utf8)
                .write(to: request.directory.appendingPathComponent("manifest.json"))
            return MakeAgentOutcome()
        }])
        let job = try maker(agent).start(MakeRequest(prompt: "my bank balance"))
        XCTAssertEqual(finish(job), .declined)
        XCTAssertEqual(job.read { $0.message }, "Your bank has no API this machine can reach without your credentials.")
        XCTAssertEqual(agent.requests.count, 1)

        #endif

    }

    func testFatalAgentErrorsDoNotRetry() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let agent = FakeAgent([{ _, _, _ in
            var o = MakeAgentOutcome()
            o.isError = true
            o.error = "Claude Code is not signed in. Run claude and log in."
            return o
        }])
        let job = try maker(agent).start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(job), .failed)
        XCTAssertEqual(agent.requests.count, 1)
        XCTAssertTrue(job.read { $0.message ?? "" }.contains("not signed in"))

        #endif

    }

    func testStartingNeedsAnAgentAndAPrompt() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let m = try maker(FakeAgent([writes(Self.good)]))
        XCTAssertThrowsError(try m.start(MakeRequest(prompt: "  ")))
        XCTAssertThrowsError(try m.start(MakeRequest(prompt: "x", agent: .codex))) { error in
            XCTAssertTrue("\(error)".contains("not installed"))
        }
        XCTAssertEqual(try m.chooseAgent(nil), .claude)

        #endif

    }

    // MARK: Approval and storage

    func testApprovingInstallsAnOrdinaryWidgetWithItsHistory() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let m = try maker(FakeAgent([writes(Self.good)]))
        let installed = Locked<[String]>([])
        m.host.widgetInstalled = { name in installed.mutate { $0.append(name) } }
        let job = try m.start(MakeRequest(prompt: "the answer", origin: "test"))
        XCTAssertEqual(finish(job), .ready)
        XCTAssertFalse(FileManager.default.fileExists(atPath: widgets.appendingPathComponent("answer.sh").path), "nothing runs before approval")
        let name = try m.approve(job.id, by: "tester")
        XCTAssertEqual(name, "answer")
        XCTAssertEqual(installed.current, ["answer"])
        let file = widgets.appendingPathComponent("answer.sh")
        let source = try String(contentsOf: file, encoding: .utf8)
        let lines = source.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "#!/bin/sh")
        XCTAssertTrue(lines[1].hasPrefix("# glance:"))
        XCTAssertEqual(lines[2], "# made: \"the answer\"")
        XCTAssertTrue(lines[3].hasPrefix("# made by Claude Code with glance make"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: file.path))
        let made = try XCTUnwrap(MakeStore.made("answer", in: widgets))
        XCTAssertEqual(made.requests, ["the answer"])
        XCTAssertEqual(made.history["history"]?.array?.first?["approvedBy"]?.string, "tester")
        XCTAssertEqual(made.history["history"]?.array?.first?["sha256"]?.string, MakeTrust.sha256(source))
        XCTAssertTrue(FileManager.default.fileExists(atPath: widgets.appendingPathComponent("made/answer.png").path))
        XCTAssertEqual(m.madeWidgets().map(\.name), ["answer"])
        XCTAssertEqual(job.read { $0.status }, .installed)
        XCTAssertThrowsError(try m.approve(job.id, by: "again"), "approval happens once")

        #endif

    }

    func testChangingAMadePageKeepsItsNameAndAddsToItsHistory() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let bigger = Self.good.replacingOccurrences(of: "\"font\":\"label\"", with: "\"font\":\"title\"")
        let agent = FakeAgent([writes(Self.good), writes(bigger)])
        let m = try maker(agent)
        let first = try m.start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(first), .ready)
        try m.approve(first.id, by: "tester")
        let second = try m.start(MakeRequest(prompt: "bigger text", refine: "answer"))
        // The agent got the current page to change.
        XCTAssertTrue(try String(contentsOf: second.directory.appendingPathComponent("widget.sh"), encoding: .utf8).contains("# made: \"the answer\""))
        XCTAssertEqual(finish(second), .ready)
        XCTAssertEqual(second.read { $0.plannedName }, "answer")
        try m.approve(second.id, by: "tester")
        let made = try XCTUnwrap(MakeStore.made("answer", in: widgets))
        XCTAssertEqual(made.requests, ["the answer", "bigger text"])
        XCTAssertTrue(made.source.contains("\"font\":\"title\""))
        XCTAssertTrue(made.source.contains("# made: \"the answer\"\n# changed: \"bigger text\""))
        XCTAssertEqual(made.source.components(separatedBy: "# made: ").count, 2, "provenance is replaced, not stacked")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: widgets.path).filter { $0.hasSuffix(".sh") }, ["answer.sh"])

        #endif

    }

    func testRiskyCodeNeedsExplicitAcceptance() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let risky = Self.good + "\nrm -rf \"$HOME/.cache/thing\"\n"
        let m = try maker(FakeAgent([writes(risky)]))
        let job = try m.start(MakeRequest(prompt: "the answer"))
        XCTAssertEqual(finish(job), .ready)
        XCTAssertTrue(job.read { $0.trust?.needsCare } ?? false)
        XCTAssertThrowsError(try m.approve(job.id, by: "tester")) { error in
            XCTAssertEqual((error as? MakeError)?.status, 428)
        }
        XCTAssertNoThrow(try m.approve(job.id, by: "tester", acceptRisks: true))

        #endif

    }

    func testTrustSummarySaysWhatTheCodeDoes() {
        let ts = """
            // glance: interval=300 title="PRs"
            import { draw, run } from "./glance.ts";
            const out = run("gh", ["pr", "list", "--json", "number"]);
            const w = await fetch("https://api.open-meteo.com/v1/forecast?x=1");
            const t = process.env.GITHUB_TOKEN;
            """
        let t = MakeTrust.analyze(source: ts, fileName: "prs.ts")
        XCTAssertEqual(t.programs, ["gh"])
        XCTAssertTrue(t.hosts.contains("api.open-meteo.com"))
        XCTAssertTrue(t.hosts.contains { $0.hasPrefix("api.github.com") }, "\(t.hosts)")
        XCTAssertTrue(t.environment.contains("GITHUB_TOKEN"))
        XCTAssertFalse(t.needsCare, "\(t.flags)")
        XCTAssertTrue(t.summaryLines.contains("EVERY 5 MIN"), "\(t.summaryLines)")
        let push = MakeTrust.analyze(source: ts + "\nrun(\"git\", [\"push\", \"--force\"]);", fileName: "prs.ts")
        XCTAssertTrue(push.needsCare)
    }

    // MARK: HTTP API

    func request(_ method: String, _ path: String, body: String? = nil, remote: String = "127.0.0.1", authorized: Bool = true, maker m: PageMaker) -> HTTPResponse {
        var query: [String: String] = [:]
        var p = path
        if let q = path.firstIndex(of: "?") {
            p = String(path[..<q])
            for pair in path[path.index(after: q)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                query[kv[0]] = kv.count > 1 ? kv[1] : ""
            }
        }
        let r = HTTPRequest(method: method, path: p, query: query, body: Data((body ?? "").utf8), remote: remote)
        return MakeRoutes.handle(r, authorized: authorized, maker: m, boards: { [] }) ?? .error(599, "not routed")
    }

    func testHTTPAPIFromStartToInstall() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let m = try maker(FakeAgent([writes(Self.good)]))
        XCTAssertEqual(request("GET", "/v1/make", authorized: false, maker: m).status, 401)
        XCTAssertEqual(request("GET", "/v1/other", maker: m).status, 599, "other paths go to the next handler")
        let overview = try JSONValue.parse(request("GET", "/v1/make", maker: m).body)
        XCTAssertEqual(overview["agent"]?.string, "claude")
        XCTAssertEqual(overview["canStart"]?.bool, true)

        XCTAssertEqual(request("POST", "/v1/make", body: #"{"prompt": "x"}"#, remote: "192.168.1.20", maker: m).status, 403, "LAN clients may not start paid runs")
        XCTAssertEqual(request("POST", "/v1/make", body: #"{}"#, maker: m).status, 400)
        let started = request("POST", "/v1/make", body: #"{"prompt": "the answer", "origin": "test"}"#, maker: m)
        XCTAssertEqual(started.status, 202)
        let id = try XCTUnwrap(try JSONValue.parse(started.body)["id"]?.string)
        XCTAssertEqual(request("POST", "/v1/make", body: #"{"prompt": "another"}"#, maker: m).status, 409)

        // Long-poll until it is ready.
        var job = JSONValue.null
        XCTAssertTrue(eventually(timeout: 60) {
            job = (try? JSONValue.parse(self.request("GET", "/v1/make/jobs/\(id)?wait=2&since=0", maker: m).body)) ?? .null
            return job["status"]?.string != "working"
        })
        XCTAssertEqual(job["status"]?.string, "ready")
        XCTAssertEqual(job["steps"]?.array?.count, 5)
        XCTAssertNotNil(job["trust"]?["sha256"]?.string)

        let png = request("GET", "/v1/make/jobs/\(id)/picture?theme=matrix", maker: m)
        XCTAssertEqual(png.status, 200)
        XCTAssertEqual(png.headers.first { $0.0 == "Content-Type" }?.1, "image/png")
        XCTAssertEqual(request("GET", "/v1/make/jobs/\(id)/picture?theme=pink", maker: m).status, 400)
        let source = try JSONValue.parse(request("GET", "/v1/make/jobs/\(id)/source", maker: m).body)
        XCTAssertTrue(source["text"]?.string?.contains("# made:") ?? false)

        XCTAssertEqual(request("POST", "/v1/make/jobs/\(id)/approve", body: "{}", remote: "10.0.0.5", maker: m).status, 403)
        XCTAssertEqual(request("POST", "/v1/make/jobs/\(id)/approve", body: #"{"sha256": "0000"}"#, maker: m).status, 409, "what was looked at must be what is installed")
        let approved = request("POST", "/v1/make/jobs/\(id)/approve", body: "{\"sha256\": \"\(job["trust"]!["sha256"]!.string!)\"}", maker: m)
        XCTAssertEqual(approved.status, 200)
        XCTAssertEqual(try JSONValue.parse(approved.body)["page"]?.string, "widget:answer")
        let list = try JSONValue.parse(request("GET", "/v1/make/widgets", maker: m).body)
        XCTAssertEqual(list["widgets"]?.array?.first?["name"]?.string, "answer")
        XCTAssertEqual(request("GET", "/v1/make/widgets/answer/picture", maker: m).status, 200)
        XCTAssertEqual(request("GET", "/v1/make/widgets/..%2Fx/picture", maker: m).status, 404)

        #endif

    }

    func testSettingsChangeOnlyFromThisMachine() throws {
        let m = try maker(FakeAgent([writes(Self.good)]))
        XCTAssertEqual(request("PUT", "/v1/make/settings", body: #"{"allowRemote": true}"#, remote: "192.168.1.20", maker: m).status, 403)
        XCTAssertEqual(request("PUT", "/v1/make/settings", body: #"{"agent": "codex", "maxAttempts": 99, "model": "haiku"}"#, maker: m).status, 200)
        XCTAssertEqual(m.settings.agent, "codex")
        XCTAssertEqual(m.settings.maxAttempts, 6, "clamped")
        XCTAssertEqual(MakeSettings.load(from: dir.appendingPathComponent("make.json")).model, "haiku", "saved")
    }

    // MARK: Board page

    func testBoardPageShowsProgressAndInstallsAfterConfirming() throws {

        #if os(Windows)

        throw XCTSkip("widgets and making pages are refused on Windows: Glance has no widget sandbox there")

        #else
        let m = try maker(FakeAgent([writes(Self.good)]))
        let job = try m.start(MakeRequest(prompt: "the answer", boards: ["b1"]))
        XCTAssertEqual(m.pageIDs(board: "b1"), [MakeScreen.pageID(job.id)])
        XCTAssertEqual(m.pageIDs(board: "b2"), [])
        let screen = MakeScreen(maker: m, jobID: job.id, boardID: "b1")
        let context = RenderContext(time: 1, theme: .neon)
        let canvas = Canvas(width: 320, height: 240)
        screen.draw(canvas, context)
        XCTAssertEqual(finish(job), .ready)
        screen.draw(canvas, context)
        // Install, then confirm on the sheet: the confirm button is on the other side.
        XCTAssertTrue(screen.handle(.tap(Point(80, 200)), context))
        screen.draw(canvas, context)
        XCTAssertEqual(job.read { $0.status }, .ready, "the first tap only opens the sheet")
        XCTAssertTrue(screen.handle(.tap(Point(240, 200)), context))
        XCTAssertEqual(job.read { $0.status }, .installed)
        XCTAssertEqual(job.read { $0.approvedBy }, "board b1")
        XCTAssertEqual(m.pageIDs(board: "b1"), [], "the being-made page goes once installed")

        #endif

    }

    // MARK: Fixtures

    static let machine = MachineFacts(os: "Linux test", timeZone: "Europe/Amsterdam", locale: "en_NL",
                                      tools: [("gh", "signed in"), ("git", "2.50")], runtimes: [("node", "v26")], codeFolders: ["~/code"])

    static func job(_ dir: URL, agent: MakeAgentKind = .claude) -> MakeJob {
        MakeJob(id: "t", request: MakeRequest(prompt: "x"), agent: agent, model: nil, directory: dir, maxAttempts: 3)
    }
}
