import Foundation
import GlanceCore
import GlanceRuntime

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// The page maker's tools, also handy by hand:
//   glanced widget-check FILE   runs a widget like a board would and judges it
//   glanced sandbox-run -- CMD  runs a command that may write only to one folder

let makeUsage = """
      glanced widget-check FILE [--out DIR] [--scale N] [--themes neon,amber,matrix] [--json] [--no-touch] [--no-sandbox] [--hide PATH]...
                                       run a widget the way a board does, save a PNG per theme, list problems
                                       (exit 0 passed, 3 failed)
      glanced sandbox-run [--dir DIR] [--timeout S] [--lines N] [--hide PATH]... -- COMMAND [ARGS...]
                                       run a command that can read and use the network but write only to DIR
    """

func widgetCheckCommand() -> Never {
    let out = option("--out")
    let scale = max(1, min(4, option("--scale").flatMap(Int.init) ?? 2))
    let themeNames = option("--themes")
    let asJSON = flag("--json")
    let noTouch = flag("--no-touch")
    let noSandbox = flag("--no-sandbox")
    var hidden: [URL] = []
    while let h = option("--hide") { hidden.append(expand(h)) }
    let file = expand(positional("FILE"))
    finishArgs()

    var o = WidgetCheck.Options()
    if let themeNames {
        let wanted = themeNames.lowercased().split(separator: ",").map(String.init)
        o.themes = Theme.all.filter { wanted.contains($0.name.lowercased()) }
        if o.themes.isEmpty { fail("--themes: no theme among \(themeNames); have neon, amber, matrix") }
    }
    o.touch = !noTouch
    if noSandbox { o.sandbox = .none }
    o.hidden = hidden
    let report = WidgetCheck.run(file, options: o)

    var pictures: [String] = []
    if let out {
        let dir = expand(out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (theme, bitmap) in report.renders {
            let url = dir.appendingPathComponent("\(theme).png")
            let image = scale == 1 ? bitmap : bitmap.scaled(width: bitmap.width * scale, height: bitmap.height * scale)
            do { try PNG.write(image, to: url) } catch { fail("cannot write \(url.path): \(error)") }
            pictures.append((out as NSString).appendingPathComponent("\(theme).png"))
        }
        try? Data((report.json.serialized() + "\n").utf8).write(to: dir.appendingPathComponent("report.json"))
        if let program = report.program {
            try? Data((program.serialized() + "\n").utf8).write(to: dir.appendingPathComponent("frame.json"))
        }
    }
    print(asJSON ? report.json.serialized() : report.text(pictures: pictures))
    exit(report.passed ? 0 : 3)
}

/// Runs a command confined to writing in one folder, for the generating
/// agent's experiments (`./try gh pr list ...`). Output is cut to `--lines`
/// so a huge reply does not flood the agent's context.
func sandboxRunCommand() -> Never {
    // Options only before `--`: what follows is the command, untouched.
    let split = args.firstIndex(of: "--") ?? args.count
    var command = Array(args[min(split + 1, args.count)...])
    args = Array(args[..<split])
    let dir = expand(option("--dir") ?? FileManager.default.currentDirectoryPath).standardizedFileURL
    let timeout = option("--timeout").flatMap(Double.init) ?? 30
    let maxLines = option("--lines").flatMap(Int.init) ?? 120
    var hidden: [URL] = []
    while let h = option("--hide") { hidden.append(expand(h)) }
    if command.isEmpty, !args.isEmpty { command = args }
    args = []
    guard !command.isEmpty else { fail("sandbox-run needs a command after --") }
    let program = command.removeFirst()
    let rest = command

    let finder = InterpreterFinder()
    let executable: URL
    if program.contains("/") || program.contains("\\") {
        executable = URL(fileURLWithPath: program, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardizedFileURL
    } else if let found = finder.find(program) {
        executable = found
    } else {
        print("\(program): command not found on this machine")
        exit(127)
    }
    // The agent's own tools stay as Glance wrote them: a command run here
    // must not be able to rewrite `./try` into something that runs outside.
    let tools = MakeBrief.toolNames.map { dir.appendingPathComponent($0) }
    let (exe, argv) = WidgetSandbox.detected.wrap(executable, rest, writable: [dir], hidden: hidden, protected: tools)
    let p = Process()
    p.executableURL = exe
    p.arguments = argv
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = finder.pathVariable
    env["NO_COLOR"] = "1"
    env["GH_PROMPT_DISABLED"] = "1"
    env["GIT_TERMINAL_PROMPT"] = "0"
    p.environment = env
    p.currentDirectoryURL = dir
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { fail("cannot start \(program): \(error)") }
    final class Box: @unchecked Sendable { var data = Data() }
    let box = Box()
    let reader = Thread {
        box.data = pipe.fileHandleForReading.readDataToEndOfFile()
    }
    reader.start()
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning, Date() < deadline { usleep(20_000) }
    var timedOut = false
    if p.isRunning {
        timedOut = true
        p.terminate()
        usleep(300_000)
        #if !os(Windows)
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        #endif
    }
    p.waitUntilExit()
    while reader.isExecuting { usleep(10_000) }
    let data = box.data
    let text = String(decoding: data, as: UTF8.self)
    var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    if lines.last == "" { lines.removeLast() }
    for line in lines.prefix(maxLines) { print(line.count > 400 ? String(line.prefix(400)) + "…" : line) }
    if lines.count > maxLines { print("… \(lines.count - maxLines) more lines cut (\(data.count) bytes in all)") }
    if timedOut { print("[stopped after \(Int(timeout)) s]") }
    exit(timedOut ? 124 : p.terminationStatus)
}
