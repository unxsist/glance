import Foundation
#if os(Windows)
import GlanceCore
#endif
import GlanceControl
import GlancePrinters
import GlanceScreens

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// glancectl printer: set up the 3D printers of the printer page and see
// what Glance hears from them (docs/printer.md). `add` and `test` talk to
// the printer themselves, so they work with or without a running engine;
// the list is kept by the engine when it runs, else in the configuration
// file.

let printerUsage = """
  printer [list]                       the printers Glance knows and what each is doing
  printer find [--seconds N]           listen for Bambu Lab printers announcing themselves on this network
  printer add [NAME] [--address ADDR --serial SN] [--code-file FILE | --code-stdin] [--yes]
                                       try the connection, remember the printer's certificate, save it;
                                       asks for the access code (never an argument); with no --address it
                                       listens first and takes the printer it hears
  printer test [NAME] [--dump FILE] [--raw]
                                       connect once, by hand, and say step by step what happened;
                                       --dump writes the printer's report with names and addresses removed
  printer show [--board B]             put the printer page on a board (the first one unless you say) and show it
  printer remove NAME                  forget a printer and delete its access code file
"""

/// The engine's client when an engine answers, else nil: the commands
/// then work on the configuration file.
func printerEngine() -> ControlClient? {
    guard let client = try? ControlClient.resolve(host: hostOption, token: tokenOption) else { return nil }
    do {
        _ = try client.call("GET", "/v1/printers", nil, timeout: 3)
        return client
    } catch let error as ControlError where error.status != 503 {
        // An engine answers, but not this question (an older one, or a wrong token).
        fail("Glance answered: \(error.message)")
    } catch {
        return nil
    }
}

func configuredPrinters(_ engine: ControlClient?) -> [PrinterSettings] {
    if let engine {
        let list = (try? engine.call("GET", "/v1/printers"))?["printers"]?.array ?? []
        return list.compactMap { PrinterSettings(json: $0) }
    }
    do {
        return try PrinterFiles.load(from: PrinterFiles.configURL)
    } catch {
        fail("cannot read \(PrinterFiles.configURL.path): \(error.localizedDescription)")
    }
}

/// The printer a command means: the named one, or the only one.
func pickPrinter(_ name: String?, from list: [PrinterSettings]) -> PrinterSettings {
    if let name {
        guard let found = list.first(where: { $0.id == PrinterSettings.slug(name) }) else {
            fail("no printer \"\(name)\"" + (list.isEmpty ? "; add one with `glancectl printer add`" : " (there is: " + list.map(\.name).joined(separator: ", ") + ")"))
        }
        return found
    }
    guard let first = list.first else { fail("no printer is set up; add one with `glancectl printer add`") }
    guard list.count == 1 else { fail("which printer? " + list.map(\.name).joined(separator: ", ")) }
    return first
}

func say(_ line: String) { print(line) }

func printerCommand() {
    let sub = optionalPositional() ?? "list"
    switch sub {
    case "list", "status":
        finishArgs()
        printerList()
    case "find":
        let seconds = option("--seconds").flatMap(Double.init) ?? 6
        finishArgs()
        let found = listenForPrinters(seconds: seconds)
        if found.isEmpty {
            say("No printer was heard in \(Int(seconds)) s.")
            say("Printers announce themselves every few seconds on the network they are on; a guest network or another")
            say("VLAN keeps that from arriving here. You can still add one by hand: glancectl printer add --address ADDR --serial SN")
            exit(2)
        }
        for a in found {
            say("\(a.suggestedName)\(a.model.map { $0 == a.suggestedName ? "" : " (\($0))" } ?? "")  address \(a.host)  serial \(a.serial)")
        }
        say("")
        say("Add one with: glancectl printer add" + (found.count > 1 ? " --address ADDR --serial SN" : ""))
    case "add":
        printerAdd()
    case "test":
        printerTest()
    case "show":
        finishArgs()
        guard let engine = printerEngine() else {
            fail("Glance is not running. Start it, then run `glancectl printer show` again; or add \"printer\" to a board's pages in the app.")
        }
        do {
            let r = try engine.call("POST", "/v1/printers/show", .object(boardOption.map { ["board": JSONValue.string($0)] } ?? [String: JSONValue]()))
            let board = r["name"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? r["board"]?.string ?? "the board"
            say(r["added"]?.bool == true ? "Added the printer page to \(board) and switched to it." : "\(board) shows the printer page.")
        } catch let error as ControlError {
            fail(error.message)
        } catch {
            fail("\(error)")
        }
    case "remove", "forget":
        let name = positional("the printer's name")
        finishArgs()
        printerRemove(name)
    default:
        fail("unknown printer command \(sub)\n\n\(printerUsage)")
    }
}

func listenForPrinters(seconds: Double) -> [BambuAnnouncement] {
    FileHandle.standardError.write(Data("Listening for printers for \(Int(seconds)) s ...\n".utf8))
    var problems: [String] = []
    let found = BambuDiscovery.listen(seconds: seconds, problems: &problems)
    for problem in problems { FileHandle.standardError.write(Data(("note: " + problem + " (another program may hold it)\n").utf8)) }
    return found
}

func printerList() {
    guard let engine = printerEngine() else {
        let list = configuredPrinters(nil)
        if list.isEmpty {
            say("No printer is set up. Add one with: glancectl printer add")
        } else {
            for p in list { say("\(p.name)  \(p.host)  serial \(p.serial)") }
            say("")
            say("Glance is not running, so nothing is connected. `glancectl printer test` tries a connection by hand.")
        }
        return
    }
    let list = (try? engine.call("GET", "/v1/printers"))?["printers"]?.array ?? []
    if list.isEmpty {
        say("No printer is set up. Add one with: glancectl printer add")
        return
    }
    for p in list {
        let name = p["name"]?.string ?? "?"
        var line = "\(name)  \(p["host"]?.string ?? "?")  "
        switch p["link"]?.string {
        case "online":
            var words = [p["phase"]?.string ?? "unknown"]
            if let stage = p["stage"]?.string { words.append(stage.lowercased()) }
            if let progress = p["progress"]?.double { words.append("\(Int((progress * 100).rounded()))%") }
            if let left = p["secondsLeft"]?.int, left > 0 { words.append("\((left + 59) / 60) min left") }
            if let code = p["error"]?["code"]?.string { words.append(code) }
            line += "online: " + words.joined(separator: ", ")
        case "silent":
            line += "connected, but the printer sends nothing"
        case "connecting":
            line += "connecting"
        default:
            line += "offline: " + (p["lastFault"]?.string ?? p["fault"]?.string ?? "no reason known")
        }
        say(line)
        if p["accessCodeFound"]?.bool == false { say("    its access code file is missing or empty: \(p["accessCode"]?.string ?? "")") }
    }
}

/// The access code from where the user put it: a file, standard input, or
/// typed without echo. Never from the command line.
func readAccessCode(file: String?, stdin fromStdin: Bool, prompt: String) -> String {
    var code: String
    if let file {
        guard let text = try? String(contentsOfFile: (file as NSString).expandingTildeInPath, encoding: .utf8) else { fail("cannot read \(file)") }
        code = text
    } else if fromStdin {
        code = readLine(strippingNewline: true) ?? ""
    } else if isatty(0) != 0, let typed = getpass(prompt) {
        code = String(cString: typed)
    } else {
        fail("no access code: type it when asked, or use --code-file FILE or --code-stdin (it is never given as an argument)")
    }
    code = code.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !code.isEmpty else { fail("the access code is empty") }
    return code
}

func describe(_ outcome: BambuProbe.Outcome, settings: PrinterSettings, pinned: Bool) {
    let words: [BambuProbe.Step: String] = [
        .reach: "reached \(settings.host):\(settings.port)",
        .handshake: "TLS handshake",
        .certificate: pinned ? "the certificate is the remembered one" : "certificate \(outcome.fingerprint ?? "?")",
        .login: "the printer accepted the access code",
        .subscribe: "listening on device/\(settings.serial)/report",
        .report: "status received",
    ]
    for step in outcome.passed {
        var line = "  ok    " + (words[step] ?? step.rawValue)
        if step == .report, let after = outcome.firstReportAfter {
            line += String(format: " after %.1f s (%d report%@, %d bytes)", after, outcome.reports, outcome.reports == 1 ? "" : "s", outcome.bytes)
        }
        say(line)
    }
    if let failed = outcome.failed {
        say("  FAIL  " + (outcome.reason ?? failed.rawValue))
        say("")
        say(BambuProbe.advice(for: failed, settings: settings))
    }
}

func printerAdd() {
    // Not --host: that is the engine's address, for every command.
    var host = option("--address")
    var serial = option("--serial")
    let codeFile = option("--code-file")
    let codeStdin = flag("--code-stdin")
    let yes = flag("--yes")
    let port = option("--port").flatMap(Int.init)
    var name = optionalPositional()
    finishArgs()

    if host == nil || serial == nil {
        let found = listenForPrinters(seconds: 6).filter { (host == nil || $0.host == host) && (serial == nil || $0.serial == serial) }
        guard let one = found.first else {
            fail("no printer was heard on this network. Give its address and serial number: glancectl printer add --address ADDR --serial SN\n(both are on the printer's screen, in its network and device settings)")
        }
        guard found.count == 1 else {
            for a in found { say("\(a.suggestedName)  address \(a.host)  serial \(a.serial)") }
            fail("several printers were heard; say which with --address ADDR --serial SN")
        }
        say("Found \(one.suggestedName)\(one.model.map { " (\($0))" } ?? "") at \(one.host), serial \(one.serial).")
        host = one.host
        serial = one.serial
        if name == nil { name = one.suggestedName }
    }
    guard let host, let serial else { fail("printer add needs --address and --serial") }

    let engine = printerEngine()
    let existing = configuredPrinters(engine)
    var settings = PrinterSettings(name: name ?? "Printer", host: host, serial: serial, accessCode: "")
    if let port { settings.port = port }
    if name == nil, existing.contains(where: { $0.id == settings.id && $0.serial != serial }) {
        fail("there is already a printer called \(settings.name); give this one a name: glancectl printer add NAME ...")
    }

    let code = readAccessCode(file: codeFile, stdin: codeStdin, prompt: "Access code of \(settings.name) (on the printer's screen, 8 characters): ")
    say("Connecting to \(settings.name) at \(host) ...")
    // The one connection that accepts whatever certificate the printer
    // shows: its fingerprint is printed and, when the user agrees, required
    // from then on.
    let outcome = BambuProbe.run(settings: settings, code: code, pin: nil)
    describe(outcome, settings: settings, pinned: false)
    guard outcome.succeeded || outcome.failed == .report, let fingerprint = outcome.fingerprint, outcome.passed.contains(.subscribe) else { exit(1) }
    if let status = outcome.status {
        say("")
        say("\(settings.name) is " + BambuProbe.summary(status) + ".")
    }

    say("")
    say("Glance will remember this printer by its certificate:")
    say("  \(fingerprint)")
    say("and from now on refuse anything else that answers at its address.")
    if !yes, isatty(0) != 0, codeStdin == false {
        FileHandle.standardOutput.write(Data("Save it? [Y/n] ".utf8))
        let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard answer.isEmpty || answer == "y" || answer == "yes" else { fail("not saved") }
    }

    let config = PrinterFiles.configURL
    let codeURL = PrinterFiles.codeURL(for: settings.id, config: config)
    do {
        settings.accessCode = try PrinterFiles.storeCode(code, at: codeURL)
    } catch {
        fail("could not write the access code to \(codeURL.path): \(error.localizedDescription)")
    }
    settings.pin = fingerprint

    if let engine {
        do {
            _ = try engine.call("POST", "/v1/printers", settings.json)
        } catch let error as ControlError {
            fail("Glance did not take the printer: \(error.message)")
        } catch {
            fail("\(error)")
        }
        say("Saved. Glance is connecting to it now; `glancectl printer` shows how it stands.")
    } else {
        var list = existing
        if let at = list.firstIndex(where: { $0.id == settings.id }) { list[at] = settings } else { list.append(settings) }
        do {
            try PrinterFiles.save(list, to: config)
        } catch {
            fail("could not write \(config.path): \(error.localizedDescription)")
        }
        say("Saved to \(config.path). Glance is not running; it connects when it starts.")
    }
    say("The access code is in \(codeURL.path), readable by you only.")
    say("To see it on a board: glancectl printer show" + (engine == nil ? " (once Glance runs)" : ""))
    if outcome.failed == .report { exit(3) }
}

func printerTest() {
    let dump = option("--dump")
    let raw = flag("--raw")
    let name = optionalPositional()
    finishArgs()
    let settings = pickPrinter(name, from: configuredPrinters(printerEngine()))
    say("\(settings.name): \(settings.host):\(settings.port), serial \(settings.serial)")
    guard let pin = settings.pin, !pin.isEmpty else {
        fail("no certificate is remembered for \(settings.name); run `glancectl printer add` again")
    }
    guard settings.keepsCodeOutOfConfig else { fail("the access code of \(settings.name) is written in the configuration; run `glancectl printer add` again to move it to a file") }
    let code = settings.resolveAccessCode()
    guard !code.isEmpty else { fail("the access code file of \(settings.name) is missing or empty (\(settings.accessCode)); run `glancectl printer add` again") }

    let outcome = BambuProbe.run(settings: settings, code: code, pin: pin)
    describe(outcome, settings: settings, pinned: true)
    if let status = outcome.status {
        say("")
        say("\(settings.name) is " + BambuProbe.summary(status) + ".")
    }
    if let dump {
        let report = raw ? outcome.report : BambuProbe.redacted(outcome.report)
        var document: [String: JSONValue] = [
            "passed": .array(outcome.passed.map { .string($0.rawValue) }),
            "reports": JSONValue(outcome.reports), "bytes": JSONValue(outcome.bytes), "otherMessages": JSONValue(outcome.otherMessages),
            "print": report,
        ]
        if let failed = outcome.failed { document["failed"] = .string(failed.rawValue) }
        if let reason = outcome.reason { document["reason"] = .string(reason) }
        do {
            let any = try JSONSerialization.jsonObject(with: Data(JSONValue.object(document).serialized().utf8))
            let data = try JSONSerialization.data(withJSONObject: any, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            // The owner's alone until they choose to share it.
            _ = FileManager.default.createFile(atPath: dump, contents: data, attributes: [.posixPermissions: 0o600])
        } catch {
            fail("could not write \(dump): \(error.localizedDescription)")
        }
        say("")
        say("Wrote \(dump)" + (raw ? " as the printer sent it: it names your print job, serial numbers and network." : " with job names, serial numbers and addresses removed; look through it before you share it."))
    }
    if !outcome.succeeded { exit(1) }
}

func printerRemove(_ name: String) {
    let engine = printerEngine()
    let list = configuredPrinters(engine)
    let settings = pickPrinter(name, from: list)
    if let engine {
        do {
            _ = try engine.call("DELETE", "/v1/printers/" + ControlClient.escape(settings.id))
        } catch let error as ControlError {
            fail(error.message)
        } catch {
            fail("\(error)")
        }
    } else {
        do {
            try PrinterFiles.save(list.filter { $0.id != settings.id }, to: PrinterFiles.configURL)
        } catch {
            fail("could not write \(PrinterFiles.configURL.path): \(error.localizedDescription)")
        }
    }
    // Only the file this command wrote: `printers/<id>.code` next to the configuration.
    let codeURL = PrinterFiles.codeURL(for: settings.id, config: PrinterFiles.configURL)
    if settings.accessCode == "${file:" + PrinterFiles.abbreviate(codeURL.path) + "}" {
        try? FileManager.default.removeItem(at: codeURL)
    }
    say("Forgot \(settings.name).")
}
