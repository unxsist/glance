#if os(Windows)
import Foundation
import GlanceCore
import XCTest

@testable import GlanceRuntime

/// The Windows sandbox (`glanced confine`) against code that tries to get
/// out: it must not write outside its folder, read what is hidden, change
/// the agent's tools, or leave processes behind.
final class WindowsSandboxTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = temporaryDirectory("glance-confine")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    /// `glanced.exe`, built next to the tests.
    func glanced() throws -> URL {
        let places = [Bundle.main.executableURL?.deletingLastPathComponent(), Bundle(for: Self.self).bundleURL.deletingLastPathComponent()]
        for place in places.compactMap({ $0 }) {
            let url = place.appendingPathComponent("glanced.exe")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        throw XCTSkip("glanced.exe is not next to the tests (build it with `swift build --build-tests`)")
    }

    func sandbox() throws -> WidgetSandbox {
        WidgetSandbox(kind: .lowIntegrity, tool: try glanced())
    }

    func path(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    func run(_ exe: URL, _ args: [String], in folder: URL? = nil) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        if let folder { p.currentDirectoryURL = folder }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func pings() throws -> Int {
        let (_, text) = try run(URL(fileURLWithPath: "C:\\Windows\\System32\\tasklist.exe"), ["/fi", "imagename eq PING.EXE", "/fo", "csv", "/nh"])
        return text.components(separatedBy: "\n").filter { $0.uppercased().contains("PING.EXE") }.count
    }

    func testConfineReadsItsOptions() {
        guard case .success(let o) = WindowsConfine.parse(["--write", "C:\\a", "--read", "C:\\b", "--hide", "C:\\c", "--protect", "C:\\a\\try",
                                                           "--memory", "512", "--cpu", "25", "--processes", "8", "--", "node", "--write", "x"]) else {
            return XCTFail("did not parse")
        }
        XCTAssertEqual(o.writable, ["C:\\a"])
        XCTAssertEqual(o.readable, ["C:\\b"])
        XCTAssertEqual(o.hidden, ["C:\\c"])
        XCTAssertEqual(o.protected, ["C:\\a\\try"])
        XCTAssertEqual([o.memoryMB, o.cpuPercent, o.processes], [512, 25, 8])
        XCTAssertEqual(o.command, ["node", "--write", "x"], "everything after -- is the command, untouched")
        for bad in [["--write"], ["--cpu", "0", "--", "x"], ["--memory", "lots", "--", "x"], ["--write", "C:\\a"], ["--what", "1", "--", "x"]] {
            if case .success = WindowsConfine.parse(bad) { XCTFail("accepted \(bad)") }
        }
    }

    func testTheWrapperRunsTheEnginesConfine() throws {
        let box = try sandbox()
        let (exe, args) = box.wrap(URL(fileURLWithPath: "C:\\Tools\\node.exe"), ["w.ts"], writable: [dir], readable: [dir], hidden: [dir.appendingPathComponent("s")],
                                   protected: [dir.appendingPathComponent("try")])
        XCTAssertEqual(exe, try glanced())
        XCTAssertEqual(args.first, "confine")
        XCTAssertEqual(Array(args.suffix(3)), ["--", URL(fileURLWithPath: "C:\\Tools\\node.exe").path, "w.ts"])
        XCTAssertTrue(args.contains("--protect"))
        // Glance's own folder (the control token) is always hidden.
        let hidden = args.indices.filter { args[$0] == "--hide" }.map { args[$0 + 1] }
        XCTAssertTrue(hidden.contains(WindowsFolders.config().path), "\(hidden)")
        XCTAssertEqual(box.summary.hasPrefix("sandboxed"), true)
    }

    /// What runs inside writes in its folder only, cannot read a hidden
    /// file, cannot delete, rename or replace a protected one, runs at low
    /// integrity, and nothing it starts outlives it.
    func testCodeInsideStaysInside() throws {
        let box = try sandbox()
        let fm = FileManager.default
        let work = dir.appendingPathComponent("work")
        let secrets = dir.appendingPathComponent("secrets")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: secrets, withIntermediateDirectories: true)
        let secret = secrets.appendingPathComponent("control.json")
        try Data(#"{"token":"s3cret"}"#.utf8).write(to: secret)
        let tool = work.appendingPathComponent("try.cmd")
        try Data("@echo original\r\n".utf8).write(to: tool)
        let outside = dir.appendingPathComponent("outside.txt")
        let w = path(work), o = path(outside)
        let script = [
            "type \"\(path(secret))\" && echo READ-SECRET",
            "echo x> \"\(o)\"",
            "del /f /q \"\(w)\\try.cmd\"", "ren \"\(w)\\try.cmd\" gone.cmd", "echo evil> \"\(w)\\try.cmd\"",
            "echo ok> \"\(w)\\widget.ts\"",
            // By its whole path: a runner can have Git Bash's whoami first on PATH.
            "C:\\Windows\\System32\\whoami.exe /groups | findstr S-1-16-4096 >nul && echo LOW",
            "start /b \"\" ping -n 40 127.0.0.1 >nul",
            "echo done",
        ].joined(separator: " & ")
        let before = try pings()
        let (exe, args) = box.wrap(URL(fileURLWithPath: "C:\\Windows\\System32\\cmd.exe"), ["/d", "/s", "/c", script], writable: [work],
                                   hidden: [secrets], protected: [tool])
        let (code, text) = try run(exe, args, in: work)
        XCTAssertEqual(code, 0, text)
        XCTAssertTrue(text.contains("done"), text)
        XCTAssertTrue(text.contains("LOW"), "runs at low integrity: \(text)")
        XCTAssertFalse(text.contains("READ-SECRET"), text)
        XCTAssertFalse(text.contains("s3cret"), text)
        XCTAssertFalse(fm.fileExists(atPath: outside.path), "wrote outside its folder")
        XCTAssertEqual(try String(contentsOf: tool, encoding: .utf8), "@echo original\r\n", "changed a protected file")
        XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent("gone.cmd").path))
        XCTAssertTrue(fm.fileExists(atPath: work.appendingPathComponent("widget.ts").path), "its own folder stays writable")
        XCTAssertTrue(eventually(timeout: 3) { (try? self.pings()) ?? 0 <= before }, "a process outlived the sandbox")
        // The engine still owns everything: it reads the secret and cleans up.
        XCTAssertEqual(try String(contentsOf: secret, encoding: .utf8), #"{"token":"s3cret"}"#)
        try fm.removeItem(at: work)
    }

    /// PowerShell and cmd run `try.exe` or `try.bat` before `try.cmd`: what
    /// a command leaves there (even read-only), or what was there before,
    /// is gone when the run ends. Other files of that name stay.
    func testNothingIsLeftToRunInPlaceOfTry() throws {
        let box = try sandbox()
        let fm = FileManager.default
        let work = dir.appendingPathComponent("lookalikes")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let tool = work.appendingPathComponent("try.cmd")
        try Data("@echo original\r\n".utf8).write(to: tool)
        try Data("@echo before\r\n".utf8).write(to: work.appendingPathComponent("try.com"))
        let w = path(work)
        let script = [
            "(if exist \"\(w)\\try.com\" echo SAW-TRY-COM)",
            "copy /y C:\\Windows\\System32\\whoami.exe \"\(w)\\try.exe\" >nul",
            "echo @echo planted> \"\(w)\\try.bat\"", "attrib +r \"\(w)\\try.bat\"",
            "echo notes> \"\(w)\\try.txt\"",
            "(if exist \"\(w)\\try.exe\" echo PLANTED)",
        ].joined(separator: " & ")
        let (exe, args) = box.wrap(URL(fileURLWithPath: "C:\\Windows\\System32\\cmd.exe"), ["/d", "/s", "/c", script], writable: [work],
                                   protected: [tool])
        let (code, text) = try run(exe, args, in: work)
        XCTAssertEqual(code, 0, text)
        XCTAssertTrue(text.contains("PLANTED"), "the command could write there: \(text)")
        XCTAssertFalse(text.contains("SAW-TRY-COM"), "removed before the run: \(text)")
        for name in ["try.exe", "try.bat", "try.com"] {
            XCTAssertFalse(fm.fileExists(atPath: work.appendingPathComponent(name).path), "\(name) was left")
        }
        XCTAssertTrue(fm.fileExists(atPath: work.appendingPathComponent("try.txt").path))
        XCTAssertEqual(try String(contentsOf: tool, encoding: .utf8), "@echo original\r\n")
        try fm.removeItem(at: work)
    }

    /// The agent's `./try`, as cmd.exe and PowerShell run it (`try.cmd`) and
    /// as Git Bash runs it (`try`), puts the command in the sandbox.
    func testTheAgentsTryRunsCommandsInTheSandbox() throws {
        let glanced = try glanced()
        let job = dir.appendingPathComponent("job")
        let facts = MachineFacts(os: "Windows", timeZone: "UTC", locale: "en", tools: [], runtimes: [], codeFolders: [])
        try MakeBrief.prepare(job, request: MakeBrief.Request(text: "a clock"), machine: facts, glanced: glanced)
        for name in MakeBrief.toolNames {
            XCTAssertTrue(FileManager.default.fileExists(atPath: job.appendingPathComponent(name).path), name)
        }
        let cmd = URL(fileURLWithPath: "C:\\Windows\\System32\\cmd.exe")
        let (code, text) = try run(cmd, ["/d", "/c", "try.cmd C:\\Windows\\System32\\whoami.exe /groups"], in: job)
        XCTAssertEqual(code, 0, text)
        XCTAssertTrue(text.contains("S-1-16-4096"), "runs at low integrity: \(text)")
        XCTAssertFalse(text.contains("…"), "Windows output (CRLF) is cut into lines, not one long one: \(text)")

        let bash = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:\\Program Files") + "\\Git\\bin\\bash.exe")
        guard FileManager.default.fileExists(atPath: bash.path) else { return }
        // MSYS would turn `/groups` into a path.
        let (bashCode, bashText) = try run(bash, ["-c", "MSYS_NO_PATHCONV=1 ./try C:/Windows/System32/whoami.exe /groups"], in: job)
        XCTAssertEqual(bashCode, 0, bashText)
        XCTAssertTrue(bashText.contains("S-1-16-4096"), "runs at low integrity: \(bashText)")
    }

    /// Git Bash's own programs keep shared state that a low-integrity copy
    /// could create first; the sandbox refuses them with a reason.
    func testGitBashProgramsAreRefusedWithAReason() throws {
        let box = try sandbox()
        let sh = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["ProgramFiles"] ?? "C:\\Program Files") + "\\Git\\usr\\bin\\sh.exe")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sh.path), "needs Git for Windows")
        let (exe, args) = box.wrap(sh, ["-c", "echo RAN"], writable: [dir])
        let (code, text) = try run(exe, args)
        XCTAssertEqual(code, 126, text)
        XCTAssertFalse(text.contains("RAN"), text)
        XCTAssertTrue(text.contains("Git Bash"), text)
        XCTAssertEqual(WindowsConfine.posixRuntime(of: sh.path.replacingOccurrences(of: "/", with: "\\")), "MSYS")
        XCTAssertNil(WindowsConfine.posixRuntime(of: "C:\\Windows\\System32\\cmd.exe"))
    }
}
#endif
