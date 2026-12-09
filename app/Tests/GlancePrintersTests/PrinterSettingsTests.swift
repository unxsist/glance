import Foundation
import GlanceControl
import XCTest

@testable import GlancePrinters

/// The `printers` list of the configuration, and where the access code
/// lives. Everything in a folder made for the test.
final class PrinterSettingsTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glance-printer-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func mode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testReadingAnEntry() throws {
        let json = try JSONValue.parse(#"""
            {"name": "X1C", "kind": "bambu", "host": "192.0.2.50", "serial": "01S00A000000000",
             "accessCode": "${file:~/.config/glance/printers/x1c.code}", "pin": "sha256:00ff", "note": "upstairs"}
            """#)
        let s = try XCTUnwrap(PrinterSettings(json: json))
        XCTAssertEqual(s.name, "X1C")
        XCTAssertEqual(s.id, "x1c")
        XCTAssertEqual(s.kind, "bambu")
        XCTAssertEqual(s.host, "192.0.2.50")
        XCTAssertEqual(s.port, 8883)
        XCTAssertEqual(s.serial, "01S00A000000000")
        XCTAssertEqual(s.pin, "sha256:00ff")
        XCTAssertTrue(s.keepsCodeOutOfConfig)
        // A field this version does not know survives a save.
        XCTAssertEqual(s.json["note"]?.string, "upstairs")
        XCTAssertEqual(PrinterSettings(json: s.json), s)
        XCTAssertNil(s.json["port"], "the usual port is not written")
    }

    func testWhatIsMissingOrOdd() throws {
        XCTAssertNil(PrinterSettings(json: try JSONValue.parse(#"{"name": "X1C", "serial": "01S00A000000000"}"#)), "no address")
        XCTAssertNil(PrinterSettings(json: try JSONValue.parse(#"{"name": "X1C", "host": "192.0.2.50"}"#)), "no serial number")
        XCTAssertNil(PrinterSettings(json: try JSONValue.parse(#""192.0.2.50""#)))
        let bare = try XCTUnwrap(PrinterSettings(json: try JSONValue.parse(#"{"host": "192.0.2.50", "serial": "01P00A000000001", "port": 8884, "kind": "Bambu"}"#)))
        XCTAssertEqual(bare.name, "01P00A000000001", "named after its serial number")
        XCTAssertEqual(bare.port, 8884)
        XCTAssertEqual(bare.json["port"]?.int, 8884)
        XCTAssertEqual(bare.kind, "bambu")
        XCTAssertNil(bare.pin)
        XCTAssertEqual(bare.resolveAccessCode(), "")
    }

    func testIdsAreSlugsOfTheName() {
        XCTAssertEqual(PrinterSettings.slug("X1C"), "x1c")
        XCTAssertEqual(PrinterSettings.slug("A1 mini (garage)"), "a1-mini-garage")
        XCTAssertEqual(PrinterSettings.slug("  P1S #2  "), "p1s-2")
        XCTAssertEqual(PrinterSettings.slug("../../etc"), "etc", "never a path")
        XCTAssertEqual(PrinterSettings.slug("打印机"), "printer")
        XCTAssertEqual(PrinterSettings.slug(""), "printer")
    }

    func testAListSkipsWhatIsNotAPrinterAndSecondUsesOfAName() throws {
        let list = PrinterSettings.list(from: try JSONValue.parse(#"""
            [{"name": "X1C", "host": "192.0.2.50", "serial": "01S00A000000000"},
             "nonsense", {"name": "broken"},
             {"name": "x1c", "host": "192.0.2.51", "serial": "01S00A000000001"},
             {"name": "P1S", "host": "192.0.2.52", "serial": "01P00A000000002"}]
            """#))
        XCTAssertEqual(list.map(\.host), ["192.0.2.50", "192.0.2.52"])
        XCTAssertEqual(PrinterSettings.list(from: nil), [])
        XCTAssertEqual(PrinterSettings.list(from: .string("x")), [])
    }

    func testTheAccessCodeLivesInItsOwnFileForTheUserOnly() throws {
        let config = folder.appendingPathComponent("glance/config.json")
        let url = PrinterFiles.codeURL(for: "x1c", config: config)
        XCTAssertEqual(url.path, folder.appendingPathComponent("glance/printers/x1c.code").path)
        let reference = try PrinterFiles.storeCode("12345678", at: url)
        // A pointer to the file, with `~` when it lies under the home folder
        // (as it does when the temporary directory is there).
        XCTAssertEqual(reference, "${file:\(PrinterFiles.abbreviate(url.path))}")
        XCTAssertEqual((String(reference.dropFirst(7).dropLast()) as NSString).expandingTildeInPath, url.path)
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "12345678\n")

        let s = PrinterSettings(name: "X1C", host: "192.0.2.50", serial: "01S00A000000000", accessCode: reference)
        XCTAssertEqual(s.resolveAccessCode(), "12345678")
        XCTAssertFalse(s.json.serialized().contains("12345678"), "the configuration only points at the code")

        // A new code replaces the old one and the file stays private,
        // also when something widened it in between.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try PrinterFiles.storeCode("87654321", at: url)
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(s.resolveAccessCode(), "87654321")
    }

    func testACodeUnderTheHomeFolderIsReferredToWithATildeWhenThatReadsBack() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let inside = home + "/.config/glance/printers/x1c.code"
        let short = PrinterFiles.abbreviate(inside)
        // Shortened, unless `~` means another folder to the reader ($HOME
        // set elsewhere); either way it reads back as the same file.
        XCTAssertTrue(short == "~/.config/glance/printers/x1c.code" || short == inside, short)
        XCTAssertEqual((short as NSString).expandingTildeInPath, inside)
        XCTAssertEqual(PrinterFiles.abbreviate("/srv/glance/x1c.code"), "/srv/glance/x1c.code")
        XCTAssertEqual(PrinterFiles.abbreviate(home + "-other/x.code"), home + "-other/x.code")
    }

    func testSavingChangesOnlyThePrintersList() throws {
        let config = folder.appendingPathComponent("glance/config.json")
        XCTAssertEqual(try PrinterFiles.load(from: config), [], "no file yet")
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"apiPort": 7878, "panels": [{"board": "a", "pages": ["clock", "printer"]}], "future": {"x": [1, 2]}}"#.utf8).write(to: config)
        XCTAssertEqual(try PrinterFiles.load(from: config), [])

        let reference = try PrinterFiles.storeCode("12345678", at: PrinterFiles.codeURL(for: "x1c", config: config))
        var printer = PrinterSettings(name: "X1C", host: "192.0.2.50", serial: "01S00A000000000", accessCode: reference, pin: "sha256:" + String(repeating: "ab", count: 32))
        try PrinterFiles.save([printer], to: config)

        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertFalse(text.contains("12345678"), "the access code never reaches the configuration")
        let saved = try JSONValue.parse(text)
        XCTAssertEqual(saved["apiPort"]?.int, 7878)
        XCTAssertEqual(saved["panels"]?.array?.first?["pages"]?.array?.map { $0.string }, ["clock", "printer"])
        XCTAssertEqual(saved["future"]?["x"]?.array?.count, 2)
        XCTAssertEqual(try PrinterFiles.load(from: config), [printer])

        printer.host = "192.0.2.77"
        try PrinterFiles.save([printer, PrinterSettings(name: "P1S", host: "192.0.2.52", serial: "01P00A000000002", accessCode: "${env:P1S_CODE}")], to: config)
        XCTAssertEqual(try PrinterFiles.load(from: config).map(\.host), ["192.0.2.77", "192.0.2.52"])
        try PrinterFiles.save([], to: config)
        XCTAssertEqual(try PrinterFiles.load(from: config), [])
        XCTAssertEqual(try JSONValue.parse(Data(contentsOf: config))["apiPort"]?.int, 7878)
    }

    func testAConfigurationThatIsNotAnObjectIsLeftAlone() throws {
        let config = folder.appendingPathComponent("config.json")
        try Data("[1, 2, 3]".utf8).write(to: config)
        XCTAssertThrowsError(try PrinterFiles.save([], to: config))
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "[1, 2, 3]")
        try Data("{ not json".utf8).write(to: config)
        XCTAssertThrowsError(try PrinterFiles.save([], to: config))
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "{ not json")
        // An empty file is a configuration with nothing in it yet.
        try Data("\n".utf8).write(to: config)
        XCTAssertEqual(try PrinterFiles.load(from: config), [])
        XCTAssertNoThrow(try PrinterFiles.save([], to: config))
    }
}
