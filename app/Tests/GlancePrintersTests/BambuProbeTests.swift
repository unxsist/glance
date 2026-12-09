import Foundation
import GlanceControl
import GlanceScreens
import XCTest

@testable import GlancePrinters

/// The connection `glancectl printer add` and `test` make by hand, against
/// the fake broker: every step it can stop at, and what it says then.
final class BambuProbeTests: XCTestCase {
    var brokers: [FakeBroker] = []

    override func tearDown() {
        for broker in brokers { broker.stop() }
        brokers = []
    }

    func broker(certificate name: String = "printer-a") throws -> FakeBroker {
        let broker = try FakeBroker(certificate: try TestCertificate.named(name))
        brokers.append(broker)
        return broker
    }

    func settings(_ broker: FakeBroker) -> PrinterSettings {
        var s = PrinterSettings(name: "X1C", host: "127.0.0.1", serial: broker.serial, accessCode: "")
        s.port = broker.port
        return s
    }

    func testTheFirstConnectionReportsTheCertificateAndWhatThePrinterIsDoing() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let out = BambuProbe.run(settings: settings(broker), code: broker.accessCode, pin: nil, wait: 5, settle: 0.2)
        XCTAssertTrue(out.succeeded, out.reason ?? "")
        XCTAssertEqual(out.passed, [.reach, .handshake, .certificate, .login, .subscribe, .report])
        XCTAssertEqual(out.fingerprint, broker.certificate.fingerprint)
        XCTAssertEqual(out.reports, 1)
        XCTAssertGreaterThan(out.bytes, 500)
        XCTAssertNotNil(out.firstReportAfter)
        let status = try XCTUnwrap(out.status)
        XCTAssertEqual(status.phase, .printing)
        XCTAssertEqual(status.link, .online)
        XCTAssertEqual(out.report["gcode_state"]?.string, "RUNNING")
        XCTAssertEqual(BambuProbe.summary(status), "printing, \"Desk stand, tilted\", 46%, layer 142/310, 108 min left, nozzle 220 C, bed 55 C, chamber 38 C, 7 of 8 filament slots filled")
        // It asked for the status and for nothing else, and said goodbye.
        XCTAssertEqual(broker.requests.map(\.topic), [broker.requestTopic])
        XCTAssertEqual(try JSONValue.parse(broker.requests[0].payload)["pushing"]?["command"]?.string, "pushall")
        let deadline = Date().addingTimeInterval(3)
        while !broker.events.contains(.goodbye), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(broker.events.contains(.goodbye))
    }

    func testAStatusThatArrivesInPiecesIsSeenWhole() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [
            Reports.status(["gcode_state": "RUNNING", "layer_num": 3, "mc_percent": 5]),
            Reports.status(["nozzle_temper": 220, "nozzle_target_temper": 220]),
            #"{"info": {"command": "get_version", "module": []}}"#,
            Reports.status(["bed_temper": 55]),
        ])
        let out = BambuProbe.run(settings: settings(broker), code: broker.accessCode, pin: broker.certificate.fingerprint, wait: 5, settle: 0.4)
        XCTAssertTrue(out.succeeded)
        XCTAssertEqual(out.reports, 3)
        XCTAssertEqual(out.otherMessages, 1)
        XCTAssertEqual(out.status?.hotend, PrinterStatus.Heat(220, target: 220))
        XCTAssertEqual(out.status?.bed, PrinterStatus.Heat(55))
        XCTAssertEqual(out.status?.layer, 3)
    }

    func testEveryStepItCanStopAt() throws {
        // The access code.
        let refusing = try broker()
        var out = BambuProbe.run(settings: settings(refusing), code: "00000000", pin: nil, wait: 2)
        XCTAssertEqual(out.failed, .login)
        XCTAssertEqual(out.passed, [.reach, .handshake, .certificate])
        XCTAssertEqual(out.reason, "the printer refused the access code (MQTT return code 5)")
        XCTAssertEqual(out.fingerprint, refusing.certificate.fingerprint, "the certificate was still seen")
        XCTAssertNil(out.status)
        XCTAssertEqual(refusing.subscriptions, [])

        let hangingUp = try broker()
        hangingUp.answerLogin(.hangUp)
        out = BambuProbe.run(settings: settings(hangingUp), code: hangingUp.accessCode, pin: nil, wait: 2)
        XCTAssertEqual(out.failed, .login)
        XCTAssertEqual(out.reason, "the printer closed the connection at login")

        // The serial number.
        let other = try broker()
        var wrong = settings(other)
        wrong.serial = "01S00A999999999"
        out = BambuProbe.run(settings: wrong, code: other.accessCode, pin: nil, wait: 2)
        XCTAssertEqual(out.failed, .subscribe)
        XCTAssertEqual(out.passed.last, .login)
        XCTAssertEqual(other.requests.count, 0)

        // A printer that lets you in and says nothing.
        let silent = try broker()
        out = BambuProbe.run(settings: settings(silent), code: silent.accessCode, pin: nil, wait: 0.4)
        XCTAssertEqual(out.failed, .report)
        XCTAssertEqual(out.passed, [.reach, .handshake, .certificate, .login, .subscribe])
        XCTAssertEqual(out.reason, "connected and subscribed, but no status report arrived in 0 s")
        XCTAssertNotNil(out.fingerprint)

        // Another certificate than the remembered one.
        let impostor = try broker(certificate: "printer-b")
        impostor.onFullStatusRequest(send: [Reports.full()])
        out = BambuProbe.run(settings: settings(impostor), code: impostor.accessCode, pin: try TestCertificate.named("printer-a").fingerprint, wait: 2)
        XCTAssertEqual(out.failed, .certificate)
        XCTAssertEqual(out.passed, [.reach, .handshake])
        XCTAssertEqual(out.fingerprint, impostor.certificate.fingerprint)
        XCTAssertEqual(impostor.applicationBytes, 0)
        XCTAssertEqual(impostor.events, [])

        // Nothing there.
        let gone = try broker()
        let nowhere = settings(gone)
        gone.stop()
        Thread.sleep(forTimeInterval: 0.3)
        out = BambuProbe.run(settings: nowhere, code: gone.accessCode, pin: nil, wait: 2)
        XCTAssertEqual(out.failed, .reach)
        XCTAssertEqual(out.passed, [])
        XCTAssertNil(out.fingerprint)
    }

    func testAdviceNamesWhatToCheck() {
        let s = PrinterSettings(name: "X1C", host: "192.0.2.50", serial: "01S00A000000000", accessCode: "")
        XCTAssertTrue(BambuProbe.advice(for: .reach, settings: s).contains("192.0.2.50"))
        XCTAssertTrue(BambuProbe.advice(for: .handshake, settings: s).contains("192.0.2.50:8883"))
        XCTAssertTrue(BambuProbe.advice(for: .certificate, settings: s).contains("glancectl printer add"))
        XCTAssertTrue(BambuProbe.advice(for: .login, settings: s).contains("access code"))
        XCTAssertTrue(BambuProbe.advice(for: .subscribe, settings: s).contains("serial number"))
        XCTAssertTrue(BambuProbe.advice(for: .report, settings: s).contains("Developer Mode"))
    }

    func testOneLineSummaries() {
        typealias S = SamplePrinterSource
        XCTAssertEqual(BambuProbe.summary(S.printer(.idle, units: 0) { $0.slots = [] }), "idle, nozzle 27 C, bed 24 C, chamber 25 C")
        XCTAssertEqual(BambuProbe.summary(S.printer(.preparing, units: 1)).hasPrefix("heating bed, \"Glance case, tilted stand\", 0%, layer 0/310, 154 min left"), true)
        XCTAssertTrue(BambuProbe.summary(S.printer(.paused, units: 1)).hasPrefix("paused (filament ran out), "))
        XCTAssertTrue(BambuProbe.summary(S.printer(.failed)).hasPrefix("failed (HMS_0700_2000_0002_0001), "))
        XCTAssertTrue(BambuProbe.summary(S.printer(.finished)).hasPrefix("finished \"Glance case, tilted stand\", "))
        XCTAssertTrue(BambuProbe.summary(S.printer(.cancelled)).hasPrefix("stopped by the user, "))
        XCTAssertTrue(BambuProbe.summary(S.printer(.printing) { $0.error = .init(code: "HMS_0500_0100_0003_0005") }).hasSuffix(", health code HMS_0500_0100_0003_0005"))
    }

    func testAReportFitToShareNamesNoJobNoSerialAndNoNetwork() throws {
        let report = try JSONValue.parse(#"""
            {"gcode_state": "RUNNING", "mc_percent": 46, "subtask_name": "Secret prototype v3", "gcode_file": "/data/Metadata/plate_1.gcode",
             "subtask_id": "123456789", "task_id": "987654321", "project_id": "55", "profile_id": "66", "job_id": 4242,
             "net": {"conf": 16, "info": [{"ip": 3232235876, "mask": 4294967040}]},
             "ipcam": {"rtsp_url": "rtsps://192.168.1.100/streaming/live/1", "ipcam_record": "enable"},
             "upgrade_state": {"sn": "01S00A123456789", "status": "IDLE", "module": [{"name": "ota", "sn": "01S00A123456789"}]},
             "ams": {"tray_now": "0", "ams": [{"id": "0", "sn": "", "tray": [{"id": "0", "tray_type": "PLA", "tray_color": "00AE42FF", "remain": 64}]}]},
             "nozzle_temper": 220, "wifi_signal": "-52dBm", "hms": [{"attr": 50331904, "code": 65543}]}
            """#)
        let safe = BambuProbe.redacted(report)
        let text = safe.serialized()
        for secret in ["Secret prototype", "plate_1", "123456789", "987654321", "4242", "3232235876", "192.168.1.100", "01S00A123456789", "ota"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        // The shape and every status value are still there to look at.
        XCTAssertEqual(safe["gcode_state"]?.string, "RUNNING")
        XCTAssertEqual(safe["mc_percent"]?.int, 46)
        XCTAssertEqual(safe["subtask_name"]?.string, "(removed)")
        XCTAssertEqual(safe["job_id"]?.int, 0)
        XCTAssertEqual(safe["net"]?["conf"]?.int, 16)
        XCTAssertEqual(safe["net"]?["info"]?.array?.first?["ip"]?.int, 0)
        XCTAssertEqual(safe["ipcam"]?["ipcam_record"]?.string, "enable")
        XCTAssertEqual(safe["upgrade_state"]?["status"]?.string, "IDLE")
        XCTAssertEqual(safe["ams"]?["ams"]?.array?.first?["sn"]?.string, "", "an empty value says as much as a removed one")
        XCTAssertEqual(safe["ams"]?["ams"]?.array?.first?["tray"]?.array?.first?["tray_color"]?.string, "00AE42FF")
        XCTAssertEqual(safe["hms"], report["hms"])
        // The page reads the same from it.
        var a = BambuPrinter(), b = BambuPrinter()
        a.apply(.object(["print": report]), at: Date(timeIntervalSince1970: 0))
        b.apply(.object(["print": safe]), at: Date(timeIntervalSince1970: 0))
        var expected = a.status(id: "x", name: "X")
        expected.file = "(removed)"
        XCTAssertEqual(b.status(id: "x", name: "X"), expected)
    }
}

/// `glancectl printer ...` as a program: the built tool against the fake
/// broker, with a home folder made for the test. No engine runs, so the
/// tool keeps the list in the configuration file.
final class GlancectlPrinterTests: XCTestCase {
    var home: URL!
    var broker: FakeBroker!
    var tool: URL!

    override func setUpWithError() throws {
        let bundle = Bundle(for: GlancectlPrinterTests.self).bundleURL
        let folders = [bundle, bundle.deletingLastPathComponent(), URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()]
        #if os(Windows)
        let name = "glancectl.exe"
        #else
        let name = "glancectl"
        #endif
        guard let found = folders.map({ $0.appendingPathComponent(name) }).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("glancectl is not built next to the tests")
        }
        tool = found
        home = FileManager.default.temporaryDirectory.appendingPathComponent("glance-printer-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        broker = try FakeBroker(certificate: try TestCertificate.named("printer-a"))
        broker.onFullStatusRequest(send: [Reports.full()])
    }

    override func tearDown() {
        broker?.stop()
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    var config: URL { home.appendingPathComponent(".config/glance/config.json") }
    var codeFile: URL { home.appendingPathComponent(".config/glance/printers/workshop.code") }

    /// Runs the tool with nothing of the user's in reach: its own home, its
    /// own configuration, and no engine to find.
    func run(_ arguments: [String], input: String? = nil) throws -> (status: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": home.path, "XDG_CONFIG_HOME": home.appendingPathComponent(".config").path,
            "GLANCE_CONFIG": config.path, "GLANCE_CONTROL_CONFIG": home.appendingPathComponent("no-engine.json").path,
        ]
        #if os(Windows)
        // Winsock needs SystemRoot; the profile folders are the test's.
        var environment = process.environment ?? [:]
        let systemRoot = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "SYSTEMROOT" }?.value ?? "C:\\Windows"
        environment["SystemRoot"] = systemRoot
        // The tool needs the Swift runtime's DLLs, which Windows finds on PATH.
        environment["PATH"] = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? systemRoot + "\\System32"
        for (key, folder) in [("USERPROFILE", ""), ("LOCALAPPDATA", "AppData/Local"), ("APPDATA", "AppData/Roaming"), ("TEMP", "Temp"), ("TMP", "Temp")] {
            let url: URL = folder.isEmpty ? home : home.appendingPathComponent(folder)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            environment[key] = url.path
        }
        process.environment = environment
        #endif
        let out = Pipe(), err = Pipe(), stdin = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        try process.run()
        if let input {
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try stdin.fileHandleForWriting.close()
        }
        let printed = out.fileHandleForReading.readDataToEndOfFile()
        let complaints = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertFalse(String(decoding: complaints, as: UTF8.self).contains("Listening"), "no test listens on the real network")
        return (process.terminationStatus, String(decoding: printed, as: UTF8.self), String(decoding: complaints, as: UTF8.self))
    }

    /// Always both, so the tool never listens on the network for a printer.
    var address: [String] { ["--address", "127.0.0.1", "--port", String(broker.port), "--serial", broker.serial] }

    func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testAddListTestAndRemove() throws {
        var r = try run(["printer"])
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.out.contains("No printer is set up"), r.out)

        // The code comes from a file (or is typed); here a file the user made.
        let typed = home.appendingPathComponent("code.txt")
        try Data((broker.accessCode + "\n").utf8).write(to: typed)
        r = try run(["printer", "add", "Workshop"] + address + ["--code-file", typed.path, "--yes"])
        XCTAssertEqual(r.status, 0, r.out + r.err)
        XCTAssertTrue(r.out.contains(broker.certificate.fingerprint), r.out)
        XCTAssertTrue(r.out.contains("Workshop is printing"), r.out)
        XCTAssertTrue(r.out.contains("Glance is not running"), r.out)
        XCTAssertFalse((r.out + r.err).contains(broker.accessCode), "the code is never printed")

        let saved = try PrinterFiles.load(from: config)
        XCTAssertEqual(saved.map(\.name), ["Workshop"])
        XCTAssertEqual(saved[0].pin, broker.certificate.fingerprint)
        XCTAssertEqual(saved[0].port, broker.port)
        // A pointer to the file (with ~ when it is under the user's real home).
        XCTAssertTrue(saved[0].accessCode.hasPrefix("${file:") && saved[0].accessCode.hasSuffix("/printers/workshop.code}"), saved[0].accessCode)
        XCTAssertEqual(saved[0].resolveAccessCode(), broker.accessCode)
        XCTAssertFalse(try String(contentsOf: config, encoding: .utf8).contains(broker.accessCode))
        XCTAssertEqual(try String(contentsOf: codeFile, encoding: .utf8), broker.accessCode + "\n")
        #if !os(Windows)  // no POSIX modes there
        XCTAssertEqual(try mode(codeFile), 0o600)
        XCTAssertEqual(try mode(codeFile.deletingLastPathComponent()), 0o700)
        #endif

        r = try run(["printer", "list"])
        XCTAssertTrue(r.out.contains("Workshop  127.0.0.1  serial \(broker.serial)"), r.out)

        // By hand, with the remembered certificate, and a report to share.
        let dump = home.appendingPathComponent("report.json")
        r = try run(["printer", "test", "--dump", dump.path])
        XCTAssertEqual(r.status, 0, r.out + r.err)
        for line in ["ok    reached 127.0.0.1", "ok    the certificate is the remembered one", "ok    the printer accepted the access code", "ok    status received", "Workshop is printing"] {
            XCTAssertTrue(r.out.contains(line), line + "\n" + r.out)
        }
        let document = try JSONValue.parse(Data(contentsOf: dump))
        XCTAssertEqual(document["print"]?["gcode_state"]?.string, "RUNNING")
        XCTAssertEqual(document["print"]?["subtask_name"]?.string, "(removed)")
        XCTAssertEqual(document["passed"]?.array?.count, 6)
        #if !os(Windows)  // no POSIX modes there
        XCTAssertEqual(try mode(dump), 0o600)
        #endif
        XCTAssertFalse(try String(contentsOf: dump, encoding: .utf8).contains(broker.accessCode))

        r = try run(["printer", "remove", "workshop"])
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertEqual(try PrinterFiles.load(from: config), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: codeFile.path), "its code file goes with it")
    }

    func testTheCodeFromStandardInputAndASecondPrinter() throws {
        var r = try run(["printer", "add", "Workshop"] + address + ["--code-stdin"], input: broker.accessCode + "\n")
        XCTAssertEqual(r.status, 0, r.out + r.err)
        r = try run(["printer", "add", "Garage P1S"] + address + ["--code-stdin"], input: broker.accessCode + "\n")
        XCTAssertEqual(r.status, 0, r.out + r.err)
        XCTAssertEqual(try PrinterFiles.load(from: config).map(\.id), ["workshop", "garage-p1s"])
        // With two, a command has to be told which.
        r = try run(["printer", "test"])
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.err.contains("which printer? Workshop, Garage P1S"), r.err)
        r = try run(["printer", "test", "garage p1s"])
        XCTAssertEqual(r.status, 0, r.out + r.err)
    }

    func testNothingIsSavedWhenThePrinterSaysNo() throws {
        var r = try run(["printer", "add", "Workshop"] + address + ["--code-stdin"], input: "00000000\n")
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.out.contains("FAIL  the printer refused the access code"), r.out)
        XCTAssertTrue(r.out.contains("Check the access code"), r.out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: codeFile.path))

        // The code is not an argument: a stray one is refused, not used.
        r = try run(["printer", "add", "Workshop", broker.accessCode] + address + ["--code-stdin"], input: "\n")
        XCTAssertNotEqual(r.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
        // And without a terminal, a file or standard input there is no code.
        r = try run(["printer", "add", "Workshop"] + address)
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.err.contains("never given as an argument"), r.err)
        XCTAssertEqual(broker.logins.count, 1, "only the first attempt reached the printer")
    }

    func testAChangedCertificateIsNamedByTheTest() throws {
        var r = try run(["printer", "add", "Workshop"] + address + ["--code-stdin"], input: broker.accessCode + "\n")
        XCTAssertEqual(r.status, 0, r.out + r.err)
        // Something else answers at the printer's address.
        let impostor = try FakeBroker(certificate: try TestCertificate.named("printer-b"))
        defer { impostor.stop() }
        var moved = try XCTUnwrap(try PrinterFiles.load(from: config).first)
        moved.port = impostor.port
        try PrinterFiles.save([moved], to: config)

        r = try run(["printer", "test"])
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.out.contains("FAIL  the printer showed \(impostor.certificate.fingerprint), not the remembered certificate"), r.out)
        XCTAssertTrue(r.out.contains("something else is answering at its address"), r.out)
        XCTAssertEqual(impostor.applicationBytes, 0)
    }
}
