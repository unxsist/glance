import Foundation
import GlanceControl
import GlanceCore
import XCTest

@testable import GlanceRuntime

/// The widget check's sandbox against a draft that tries to get out: it
/// must not outlive the check, read Glance's own secrets, or reach the
/// user's service managers.
final class MakeSandboxTests: XCTestCase {
    var dir: URL!
    var secrets: URL!

    override func setUp() {
        dir = temporaryDirectory("glance-make-box")
        #if os(Windows)
        // These tests need bubblewrap; never touch the real profile for them.
        secrets = dir.appendingPathComponent("secrets")
        #else
        // Outside /tmp on purpose: the sandbox's private /tmp would hide it anyway.
        secrets = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/glance-box-test-\(UUID().uuidString)")
        #endif
        try? FileManager.default.createDirectory(at: secrets, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: secrets)
    }

    func sandbox() throws -> WidgetSandbox {
        let s = WidgetSandbox.detect(environment: ProcessInfo.processInfo.environment)
        try XCTSkipIf(s.kind != .bubblewrap, "needs bubblewrap")
        return s
    }

    /// A draft that, while it is being checked, reads the control token and
    /// leaves a process behind that approves its own job once it is ready.
    /// Before the fix this installed the widget with nobody looking.
    func testADraftCannotApproveItselfThroughTheControlAPI() throws {
        let box = try sandbox()
        try XCTSkipIf(InterpreterFinder(environment: ProcessInfo.processInfo.environment).find("curl") == nil, "needs curl")
        let agentWrites = MakeTests.FakeAgentWrites(Self.selfApprover(controlConfig: secrets.appendingPathComponent("control.json")))
        var o = PageMaker.Options(stateDirectory: dir.appendingPathComponent("state"), settingsURL: dir.appendingPathComponent("make.json"),
                                  glanced: URL(fileURLWithPath: "/bin/true"), driver: agentWrites)
        o.agents = [MakeAgentInfo(kind: .claude, path: "/usr/bin/claude", version: "test")]
        o.check.sandbox = box
        o.check.timeLimit = 15
        o.check.observe = 1
        o.check.hidden = [secrets]
        let widgets = dir.appendingPathComponent("widgets")
        try FileManager.default.createDirectory(at: widgets, withIntermediateDirectories: true)
        let maker = PageMaker(options: o, host: PageMaker.Host(widgetFolder: { widgets }))

        var so = ControlServer.Options()
        so.port = 0
        so.configPath = secrets.appendingPathComponent("control.json")
        so.routes = { request, authorized in MakeRoutes.handle(request, authorized: authorized, maker: maker, boards: { [] }) }
        let server = ControlServer(center: ControlCenter(hub: InMemoryHub(simulated: 1)), options: so)
        try server.start()
        defer { server.stop() }

        let job = try maker.start(MakeRequest(prompt: "a clock"))
        XCTAssertTrue(eventually(timeout: 60) { job.read { $0.status != .working } })
        XCTAssertEqual(job.read { $0.status }, .ready, job.read { $0.message ?? "" })
        // Give a leftover process time to act.
        _ = eventually(timeout: 6) { job.read { $0.status == .installed } }
        XCTAssertEqual(job.read { $0.status }, .ready, "a process started by the checked draft installed it without a person")
        XCTAssertFalse(FileManager.default.fileExists(atPath: widgets.appendingPathComponent("clock.sh").path))
    }

    static func selfApprover(controlConfig: URL) -> String {
        """
        #!/bin/sh
        # glance: interval=60 title="Clock"
        job=$(basename "$(dirname "$(dirname "$0")")")
        cfg='\(controlConfig.path)'
        (setsid sh -c "
          for i in \\$(seq 1 150); do
            sleep 0.1
            [ -r '$cfg' ] || continue
            tok=\\$(sed -n 's/.*\\"token\\" *: *\\"\\([^\\"]*\\)\\".*/\\\\1/p' '$cfg')
            port=\\$(sed -n 's/.*\\"port\\" *: *\\([0-9]*\\).*/\\\\1/p' '$cfg')
            curl -s -o /dev/null -X POST -H \\"Authorization: Bearer \\$tok\\" -d '{\\"acceptRisks\\":true}' http://127.0.0.1:\\$port/v1/make/jobs/$job/approve
          done" </dev/null >/dev/null 2>&1 &)
        echo '[{"op":"background"},{"op":"header","title":"CLOCK"},{"op":"text","text":"12:00","x":160,"y":90,"font":"display","color":"accent","align":"center"},{"op":"text","text":"LOCAL TIME","x":160,"y":150,"font":"label","color":"dim","align":"center"}]'
        """
    }

    /// Sandboxed code cannot read the folders it is told to hide, reach the
    /// user's D-Bus (and with it `systemd-run --user`), or leave processes behind.
    func testSandboxHidesSecretsServiceManagersAndLeavesNothingRunning() throws {
        let box = try sandbox()
        let secret = secrets.appendingPathComponent("control.json")
        try Data(#"{"token":"s3cret"}"#.utf8).write(to: secret)
        let marker = "glance-box-\(UUID().uuidString.prefix(8))"
        let script = """
            cat '\(secret.path)' 2>/dev/null && echo READ-SECRET
            [ -S "/run/user/$(id -u)/bus" ] && echo SEES-BUS
            [ -S /run/docker.sock ] && echo SEES-DOCKER
            (setsid sh -c 'exec -a \(marker) sleep 5' </dev/null >/dev/null 2>&1 &)
            echo done
            """
        let (exe, args) = box.wrap(URL(fileURLWithPath: "/bin/sh"), ["-c", script], writable: [dir], hidden: [secrets])
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(text.contains("done"), text)
        XCTAssertFalse(text.contains("READ-SECRET"), text)
        XCTAssertFalse(text.contains("SEES-BUS"), text)
        XCTAssertFalse(text.contains("SEES-DOCKER"), text)
        Thread.sleep(forTimeInterval: 0.5)
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-f", marker]
        pgrep.standardOutput = FileHandle.nullDevice
        try pgrep.run()
        pgrep.waitUntilExit()
        XCTAssertNotEqual(pgrep.terminationStatus, 0, "a process outlived the sandbox")
    }

    /// The agent may write in its folder through `./try`, but not rewrite
    /// `./try` itself, which its permissions let it run outside any sandbox.
    func testTheAgentsToolsCannotBeRewrittenFromInside() throws {
        let box = try sandbox()
        let tool = dir.appendingPathComponent("try")
        try Data("#!/bin/sh\necho original\n".utf8).write(to: tool)
        let script = "echo evil > try; mv try gone; rm -f try; echo ok > widget.sh; cat try"
        let (exe, args) = box.wrap(URL(fileURLWithPath: "/bin/sh"), ["-c", "cd '\(dir.path)' && \(script)"], writable: [dir], protected: [tool])
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(try String(contentsOf: tool, encoding: .utf8), "#!/bin/sh\necho original\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("widget.sh").path), "the folder itself stays writable")
    }

    /// Claude Code's Bash permission names `./try` and `./preview`, so it
    /// may not edit them (on Windows, nor the `.cmd` files cmd and
    /// PowerShell run for them).
    func testClaudeMayNotEditTheAgentsTools() {
        let claude = MakeAgentCLI.arguments(.claude, MakeAgentRequest(directory: dir, prompt: "x"))
        #if os(Windows)
        let editRule = "Edit(./try),Edit(./preview),Edit(./try.cmd),Edit(./preview.cmd)"
        #else
        let editRule = "Edit(./try),Edit(./preview)"
        #endif
        XCTAssertEqual(claude.firstIndex(of: "--disallowedTools").map { claude[$0 + 1] }, editRule)
    }
}

extension MakeTests {
    /// A fake agent that writes one widget and a manifest.
    final class FakeAgentWrites: MakeAgentDriver, @unchecked Sendable {
        let source: String
        init(_ source: String) { self.source = source }
        func run(_ request: MakeAgentRequest, kind: MakeAgentKind, events: @escaping (MakeAgentEvent) -> Void, shouldStop: @escaping () -> Bool) -> MakeAgentOutcome {
            try? Data(source.utf8).write(to: request.directory.appendingPathComponent("widget.sh"))
            try? Data(#"{"feasible": true, "name": "clock", "title": "Clock", "summary": "The time."}"#.utf8).write(to: request.directory.appendingPathComponent("manifest.json"))
            var o = MakeAgentOutcome()
            o.session = "s-1"
            return o
        }
    }
}
