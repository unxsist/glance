import Foundation
import GlanceControl
import GlanceCore
import GlanceScreens
import XCTest

@testable import GlancePrinters

#if os(Windows)
final class BambuLinkTests: XCTestCase {
    func testNotOnWindows() throws {
        throw XCTSkip("printer TLS is not implemented on Windows yet (it would use SChannel)")
    }
}
#else
/// The connection to a printer, against the fake broker over real TLS on
/// this computer: what Glance shows for each thing a printer can do, what
/// it sends, and what it never sends.
final class BambuLinkTests: XCTestCase {
    var folder: URL!
    var brokers: [FakeBroker] = []
    var links: [BambuLink] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glance-printer-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        for link in links { link.stop() }
        for broker in brokers { broker.stop() }
        links = []
        brokers = []
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Helpers

    func broker(certificate name: String = "printer-a") throws -> FakeBroker {
        let broker = try FakeBroker(certificate: try TestCertificate.named(name))
        brokers.append(broker)
        return broker
    }

    /// Settings as `glancectl printer add` writes them: the code in its own
    /// file, the certificate's fingerprint remembered.
    func settings(for broker: FakeBroker, name: String = "X1C", code: String? = nil, pin: String? = nil, remember: Bool = true) throws -> PrinterSettings {
        let reference = try PrinterFiles.storeCode(code ?? broker.accessCode, at: folder.appendingPathComponent("\(name).code"))
        var s = PrinterSettings(name: name, host: "127.0.0.1", serial: broker.serial, accessCode: reference, pin: remember ? (pin ?? broker.certificate.fingerprint) : nil)
        s.port = broker.port
        return s
    }

    /// The link's timing with the seconds taken out.
    var quick: BambuLink.Options {
        var o = BambuLink.Options()
        o.retryDelays = [0.05]
        o.silentAfter = 0.2
        o.offlineGrace = 0.6
        o.connectTimeout = 4
        return o
    }

    func start(_ settings: PrinterSettings, _ options: BambuLink.Options? = nil) -> BambuLink {
        let link = BambuLink(settings: settings, options: options ?? quick)
        links.append(link)
        link.start()
        return link
    }

    func wait(_ what: String, seconds: Double = 8, file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if done() { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTFail("waited \(seconds) s for: \(what)", file: file, line: line)
    }

    /// Pushes a report and waits until the link has taken it in.
    func push(_ report: String, to broker: FakeBroker, _ link: BambuLink, file: StaticString = #filePath, line: UInt = #line) {
        let before = link.diagnostics.messages
        broker.push(report)
        wait("the pushed report", file: file, line: line) { link.diagnostics.messages > before }
    }

    // MARK: What Glance sends

    func testItLogsInSubscribesAndAsksOnceForTheFullStatus() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let link = start(try settings(for: broker))
        wait("the first report") { link.status.link == .online }

        let events = broker.events
        guard case .login(let user, let password, let clientID, let keepAlive, let clean)? = events.first else { return XCTFail("no login: \(events)") }
        XCTAssertEqual(user, "bblp")
        XCTAssertEqual(password, broker.accessCode)
        XCTAssertTrue(clientID.hasPrefix("glance-"))
        XCTAssertEqual(keepAlive, 30)
        XCTAssertTrue(clean)
        XCTAssertEqual(broker.subscriptions, ["device/01S00A000000000/report"])
        XCTAssertEqual(broker.requests.map(\.topic), ["device/01S00A000000000/request"])
        // The documented request, word for word.
        XCTAssertEqual(
            try JSONValue.parse(broker.requests[0].payload),
            try JSONValue.parse(#"{"pushing": {"sequence_id": "0", "command": "pushall", "version": 1, "push_target": 1}}"#))
    }

    /// Read-only: through a whole session with reports, a drop and a
    /// reconnect, the only thing ever published is the status request.
    func testItNeverSendsAnythingThatChangesThePrinter() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }
        push(Reports.status(["gcode_state": "PAUSE", "stg_cur": 16]), to: broker, link)
        push(Reports.status(["gcode_state": "FAILED", "print_error": 117_473_286]), to: broker, link)
        broker.dropClients()
        wait("the second connection") { broker.requests.count == 2 }
        link.stop()
        wait("the goodbye") { broker.events.contains(.goodbye) }

        for request in broker.requests {
            XCTAssertEqual(request.topic, broker.requestTopic)
            let json = try JSONValue.parse(request.payload)
            XCTAssertEqual(json.object?.keys.sorted(), ["pushing"], "only a status request, never print, system, gcode_line or anything else")
            XCTAssertEqual(json["pushing"]?["command"]?.string, "pushall")
        }
        XCTAssertEqual(broker.requests.count, 2, "one request per connection")
        XCTAssertEqual(Set(broker.subscriptions), [broker.reportTopic])
    }

    // MARK: Reports

    func testFullReportsFromAnX1() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }

        var s = link.status
        XCTAssertEqual(s.id, "x1c")
        XCTAssertEqual(s.name, "X1C")
        XCTAssertEqual(s.phase, .printing)
        XCTAssertEqual(s.stage, "Printing")
        XCTAssertEqual(s.progress, 0.46)
        XCTAssertEqual(s.layer, 142)
        XCTAssertEqual(s.totalLayers, 310)
        XCTAssertEqual(s.secondsLeft, 108 * 60)
        XCTAssertEqual(s.file, "Desk stand, tilted")
        XCTAssertEqual(s.nozzles, [PrinterStatus.Heat(220, target: 220)])
        XCTAssertEqual(s.bed, PrinterStatus.Heat(55, target: 55))
        XCTAssertEqual(s.chamber, PrinterStatus.Heat(38))
        XCTAssertEqual(s.speed, "Standard")
        XCTAssertEqual(s.signal, -52)
        XCTAssertNil(s.error)
        XCTAssertEqual(s.slots.count, 8)
        XCTAssertNotNil(s.updatedAt)

        // The X1 repeats everything; the next report replaces the last.
        push(Reports.full(percent: 47, layer: 145, minutesLeft: 106, nozzle: (219, 220)), to: broker, link)
        s = link.status
        XCTAssertEqual(s.progress, 0.47)
        XCTAssertEqual(s.layer, 145)
        XCTAssertEqual(s.secondsLeft, 106 * 60)
        XCTAssertEqual(s.hotend, PrinterStatus.Heat(219, target: 220))
        XCTAssertEqual(s.slots.count, 8)
    }

    func testPartialReportsFromAP1AreMergedIntoWhatIsKnown() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let link = start(try settings(for: broker, name: "P1S"))
        wait("online") { link.status.link == .online }
        let whole = link.status

        // The P1 and A1 send only what changed.
        push(Reports.status(["mc_percent": 47, "mc_remaining_time": 106]), to: broker, link)
        push(Reports.status(["nozzle_temper": 218.5]), to: broker, link)
        push(Reports.status(["layer_num": 143]), to: broker, link)
        var s = link.status
        XCTAssertEqual(s.progress, 0.47)
        XCTAssertEqual(s.secondsLeft, 106 * 60)
        XCTAssertEqual(s.layer, 143)
        XCTAssertEqual(s.hotend, PrinterStatus.Heat(218.5, target: 220))
        // Nothing that was not mentioned is lost.
        XCTAssertEqual(s.phase, .printing)
        XCTAssertEqual(s.file, whole.file)
        XCTAssertEqual(s.totalLayers, 310)
        XCTAssertEqual(s.bed, whole.bed)
        XCTAssertEqual(s.chamber, whole.chamber)
        XCTAssertEqual(s.slots, whole.slots)
        XCTAssertEqual(s.speed, "Standard")

        // One tray's remaining filament, sent as a fragment of the unit list.
        push(Reports.status(["ams": ["ams": [["id": "0", "tray": [["id": "1", "remain": 9]]]]]]), to: broker, link)
        s = link.status
        XCTAssertEqual(s.slots.count, 8)
        XCTAssertEqual(s.slots[1].remaining, 9)
        XCTAssertEqual(s.slots[1].material, "PLA")
        XCTAssertEqual(s.slots[1].color, Color(0x101010))
        XCTAssertEqual(s.slots[0], whole.slots[0])
        XCTAssertEqual(Array(s.slots[2...]), Array(whole.slots[2...]))

        // The other tray is now feeding: unit B, second slot.
        push(Reports.status(["ams": ["tray_now": "5"]]), to: broker, link)
        s = link.status
        XCTAssertEqual(s.slots.filter(\.active).map { [$0.unit, $0.index] }, [[1, 1]])
    }

    func testAPrintFromStartToFinish() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full(state: "IDLE", percent: 0, layer: 0, of: 0, minutesLeft: 0, stage: -1, nozzle: (26, 0), bed: (24, 0), chamber: 25)])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }
        XCTAssertEqual(link.status.phase, .idle)
        XCTAssertNil(link.status.stage)
        XCTAssertNil(link.status.hotend?.target)
        XCTAssertNil(link.status.endedAt)

        push(Reports.status(["gcode_state": "PREPARE", "subtask_name": "Cable clip x12", "total_layer_num": 60, "mc_remaining_time": 34]), to: broker, link)
        XCTAssertEqual(link.status.phase, .preparing)
        XCTAssertEqual(link.status.file, "Cable clip x12")

        // The printer calls heating and levelling "running" already.
        push(Reports.status(["gcode_state": "RUNNING", "stg_cur": 2, "bed_target_temper": 55, "bed_temper": 31]), to: broker, link)
        XCTAssertEqual(link.status.phase, .preparing)
        XCTAssertEqual(link.status.stage, "Heating bed")
        XCTAssertEqual(link.status.bed?.isHeating, true)
        push(Reports.status(["stg_cur": 1]), to: broker, link)
        XCTAssertEqual(link.status.stage, "Levelling bed")
        push(Reports.status(["stg_cur": 14, "nozzle_target_temper": 220, "nozzle_temper": 180]), to: broker, link)
        XCTAssertEqual(link.status.stage, "Cleaning nozzle")

        push(Reports.status(["stg_cur": 0, "layer_num": 1, "mc_percent": 2, "mc_remaining_time": 33, "nozzle_temper": 220, "bed_temper": 55]), to: broker, link)
        XCTAssertEqual(link.status.phase, .printing)
        XCTAssertEqual(link.status.layer, 1)
        XCTAssertEqual(link.status.totalLayers, 60)
        XCTAssertNotNil(link.status.finishDate)
        XCTAssertTrue(link.status.isBusy)

        push(Reports.status(["layer_num": 30, "mc_percent": 50, "mc_remaining_time": 17]), to: broker, link)
        XCTAssertEqual(link.status.progress, 0.5)
        // Minutes, as ha-bambulab reads the field.
        XCTAssertEqual(link.status.secondsLeft, 17 * 60)

        push(Reports.status(["gcode_state": "FINISH", "layer_num": 60, "mc_percent": 100, "mc_remaining_time": 0, "nozzle_target_temper": 0, "bed_target_temper": 0]), to: broker, link)
        let done = link.status
        XCTAssertEqual(done.phase, .finished)
        XCTAssertEqual(done.progress, 1)
        XCTAssertNotNil(done.endedAt)
        XCTAssertNil(done.stage)
        XCTAssertNil(done.finishDate)
        XCTAssertFalse(done.isBusy)
        XCTAssertNil(done.error)

        // The next job forgets the last one's ending.
        push(Reports.status(["gcode_state": "PREPARE", "mc_percent": 0, "layer_num": 0]), to: broker, link)
        XCTAssertEqual(link.status.phase, .preparing)
        XCTAssertNil(link.status.endedAt)
    }

    func testAPauseAndWhy() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }

        push(Reports.status(["gcode_state": "PAUSE", "stg_cur": 16]), to: broker, link)
        XCTAssertEqual(link.status.phase, .paused)
        XCTAssertEqual(link.status.stage, "Paused by user")
        XCTAssertTrue(link.status.isBusy)
        XCTAssertNil(link.status.endedAt, "a pause is not an ending")
        XCTAssertEqual(link.status.layer, 142)

        push(Reports.status(["stg_cur": 6]), to: broker, link)
        XCTAssertEqual(link.status.stage, "Filament ran out")

        push(Reports.status(["gcode_state": "RUNNING", "stg_cur": 0]), to: broker, link)
        XCTAssertEqual(link.status.phase, .printing)
        XCTAssertEqual(link.status.stage, "Printing")
    }

    func testAnErrorWithItsCode() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full(percent: 38, layer: 118)])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }

        // attr 0x03000100, code 0x00010007: HMS_0300_0100_0001_0007.
        push(Reports.status([
            "gcode_state": "FAILED", "print_error": 117_473_286,
            "hms": [["attr": 50_331_904, "code": 65543]],
            "nozzle_target_temper": 0, "bed_target_temper": 0,
        ]), to: broker, link)
        var s = link.status
        XCTAssertEqual(s.phase, .failed)
        XCTAssertEqual(s.error, PrinterStatus.Problem(code: "HMS_0300_0100_0001_0007", part: "Motion", severity: "fatal"))
        XCTAssertEqual(s.layer, 118)
        XCTAssertEqual(s.progress, 0.38)
        XCTAssertNotNil(s.endedAt)

        // The list is only emptied by an empty list.
        push(Reports.status(["mc_percent": 38]), to: broker, link)
        XCTAssertNotNil(link.status.error)
        push(Reports.status(["hms": [Any](), "print_error": 0]), to: broker, link)
        s = link.status
        XCTAssertNil(s.error)
        XCTAssertEqual(s.phase, .failed)
    }

    func testAPrintTheUserStopped() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }

        // 0x0300400C says "cancelled"; the printer clears it a moment later.
        push(Reports.status(["gcode_state": "FAILED", "print_error": 50_348_044]), to: broker, link)
        XCTAssertEqual(link.status.phase, .cancelled)
        XCTAssertNil(link.status.error)
        push(Reports.status(["print_error": 0]), to: broker, link)
        XCTAssertEqual(link.status.phase, .cancelled, "still a stop, not a failure, after the code is cleared")
        XCTAssertNil(link.status.error)
    }

    func testTwoMaterialUnitsWithSeveralSpools() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full(ams: Reports.ams(Reports.twoUnits, trayNow: 6, trayBits: "7f", unitBits: "3"))])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }

        let slots = link.status.slots
        XCTAssertEqual(slots.map(\.unit), [0, 0, 0, 0, 1, 1, 1, 1])
        XCTAssertEqual(slots.map(\.index), [0, 1, 2, 3, 0, 1, 2, 3])
        XCTAssertEqual(slots.map(\.material), ["PLA", "PLA", "PETG", "PLA", "PETG", "PLA", "TPU", ""])
        XCTAssertEqual(slots[0].color, Color(0x00AE42))
        XCTAssertEqual(slots[4].color, Color(0x0A6CF5))
        XCTAssertEqual(slots.map(\.remaining), [64, 12, 88, 41, 73, 97, 55, nil])
        XCTAssertTrue(slots[7].isEmpty)
        // tray_now 6: unit 1, third slot.
        XCTAssertEqual(slots.map(\.active), [false, false, false, false, false, false, true, false])

        // A spool is taken out: the tray arrives as nothing but its id.
        push(Reports.status(["ams": ["ams": [["id": "0", "tray": [["id": "3"]]]], "tray_exist_bits": "77"]]), to: broker, link)
        XCTAssertTrue(link.status.slots[3].isEmpty)
        XCTAssertEqual(link.status.slots[2].material, "PETG")

        // Nothing loaded.
        push(Reports.status(["ams": ["tray_now": "255"]]), to: broker, link)
        XCTAssertEqual(link.status.slots.filter(\.active).count, 0)
    }

    func testNoMaterialUnitOnlyTheSpoolHolder() throws {
        let broker = try broker()
        let holder: [String: Any] = ["id": "254", "tray_type": "PETG", "tray_color": "FF6A13FF", "remain": -1]
        broker.onFullStatusRequest(send: [
            Reports.full(ams: ["ams": [Any](), "ams_exist_bits": "0", "tray_exist_bits": "0", "tray_now": "254"], extra: ["vt_tray": holder]),
        ])
        let link = start(try settings(for: broker, name: "A1 mini"))
        wait("online") { link.status.link == .online }
        XCTAssertEqual(link.status.id, "a1-mini")
        XCTAssertEqual(link.status.slots, [PrinterStatus.Slot(unit: PrinterStatus.Slot.external, index: 0, color: Color(0xFF6A13), material: "PETG", active: true)])
    }

    func testAPrinterThatSendsNoMaterialFieldsAtAll() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.status(["gcode_state": "IDLE", "nozzle_temper": 25, "bed_temper": 24])])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }
        XCTAssertEqual(link.status.slots, [])
        XCTAssertEqual(link.status.phase, .idle)
        XCTAssertNil(link.status.chamber)
    }

    func testMessagesThatAreNotStatusReportsChangeNothing() throws {
        let broker = try broker()
        let link = start(try settings(for: broker))
        wait("the subscription") { broker.subscribers == 1 }

        broker.push(#"{"info": {"command": "get_version", "sequence_id": "1", "module": [{"name": "ota", "sw_ver": "01.08.02.00"}]}}"#)
        broker.push(#"{"print": {"command": "gcode_line", "sequence_id": "2", "result": "success"}}"#)
        broker.push("not json at all")
        broker.push(Reports.full(), topic: "device/SOMEONE-ELSE/report")
        wait("the four messages") { link.diagnostics.messages == 4 }
        XCTAssertNotEqual(link.status.link, .online)
        XCTAssertEqual(link.status.phase, .unknown)

        push(Reports.full(), to: broker, link)
        XCTAssertEqual(link.status.link, .online)
        XCTAssertEqual(link.status.phase, .printing)
    }

    // MARK: Trouble with the connection

    func testAPrinterThatDropsTheConnectionIsReconnectedAndAskedAgain() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        var options = quick
        options.offlineGrace = 30
        let link = start(try settings(for: broker), options)
        wait("online") { link.status.link == .online }

        broker.onFullStatusRequest(send: [Reports.full(percent: 52, layer: 160)])
        broker.dropClients()
        wait("the second login") { broker.logins.count == 2 }
        // A short drop does not blank the page.
        XCTAssertEqual(link.status.link, .online)
        XCTAssertEqual(link.status.phase, .printing)
        wait("the fresh status") { link.status.layer == 160 }
        XCTAssertEqual(link.status.link, .online)
        XCTAssertEqual(link.diagnostics.connections, 2)
        XCTAssertEqual(broker.requests.count, 2, "the full status is asked for once per connection")
    }

    func testAPrinterThatStaysAwayGoesOfflineAndKeepsItsLastState() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        let link = start(try settings(for: broker))
        wait("online") { link.status.link == .online }

        broker.stop()
        wait("offline") { link.status.link == .offline(.unreachable) }
        // What it was doing stays readable (the page draws it dimmed).
        XCTAssertEqual(link.status.phase, .printing)
        XCTAssertEqual(link.status.layer, 142)
        XCTAssertFalse(link.status.isBusy)
        XCTAssertNotNil(link.diagnostics.lastFault)
    }

    func testNothingAtTheAddress() throws {
        let broker = try broker()
        let settings = try settings(for: broker)
        broker.stop()
        // The listener is gone; give its port a moment to close.
        Thread.sleep(forTimeInterval: 0.2)
        let link = start(settings)
        wait("offline") { link.status.link == .offline(.unreachable) }
        XCTAssertEqual(link.status.phase, .unknown)
        XCTAssertEqual(link.diagnostics.connections, 0)
    }

    func testAWrongAccessCode() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        var options = quick
        options.refusedDelay = 60
        let link = start(try settings(for: broker, code: "00000000"), options)
        wait("the refusal") { link.status.link == .offline(.accessDenied) }

        XCTAssertEqual(broker.subscriptions, [], "nothing after a refused login")
        XCTAssertEqual(broker.requests.count, 0)
        XCTAssertEqual(link.status.phase, .unknown)
        // A refused code is not tried over and over.
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(broker.logins.count, 1)
        XCTAssertEqual(link.diagnostics.lastFault, "the printer refused the access code (MQTT return code 5)")
    }

    func testAWrongAccessCodeIsTriedAgainLaterAndARightOneThenWorks() throws {
        let broker = try broker()
        broker.onFullStatusRequest(send: [Reports.full()])
        var options = quick
        options.refusedDelay = 0.2
        let settings = try settings(for: broker, code: "00000000")
        let link = start(settings, options)
        wait("the refusal") { link.status.link == .offline(.accessDenied) }
        // The owner corrects the code file; no restart is needed.
        try PrinterFiles.storeCode(broker.accessCode, at: folder.appendingPathComponent("X1C.code"))
        wait("online") { link.status.link == .online }
        XCTAssertEqual(link.status.phase, .printing)
    }

    func testEveryWayAPrinterSaysNoAtLogin() throws {
        let cases: [(FakeBroker.LoginAnswer, PrinterStatus.LinkFault)] = [
            (.refuse(4), .accessDenied),
            (.refuse(5), .accessDenied),
            (.refuse(3), .other("The printer refused the connection (code 3)")),
            (.hangUp, .other("The printer closed the connection at login: check the access code")),
        ]
        for (answer, fault) in cases {
            let broker = try broker()
            broker.answerLogin(answer)
            let link = start(try settings(for: broker))
            wait("\(fault)") { link.status.link == .offline(fault) }
            XCTAssertEqual(broker.subscriptions, [])
            link.stop()
        }
    }

    func testAWrongSerialNumber() throws {
        let broker = try broker()
        var settings = try settings(for: broker)
        settings.serial = "01S00A999999999"
        let link = start(settings)
        wait("the fault") { link.status.link == .offline(.other("The printer closed the connection at subscribe: check the serial number")) }
        XCTAssertEqual(broker.subscriptions, ["device/01S00A999999999/report"])
        XCTAssertEqual(broker.requests.count, 0)

        let refusing = try self.broker()
        refusing.answerSubscribe(.refuse)
        let second = start(try self.settings(for: refusing, name: "Second"))
        wait("the refusal") { second.status.link == .offline(.other("The printer refused the subscription: check the serial number")) }
        XCTAssertEqual(refusing.requests.count, 0)
    }

    func testAMissingAccessCodeFile() throws {
        let broker = try broker()
        var settings = try settings(for: broker)
        settings.accessCode = "${file:" + folder.appendingPathComponent("gone.code").path + "}"
        let link = start(settings)
        wait("the fault") { link.status.link == .offline(.accessDenied) }
        XCTAssertEqual(broker.accepted, 0, "no code, no connection")
    }

    func testAConnectedPrinterThatSendsNothingIsShownAsSilent() throws {
        let broker = try broker()
        let link = start(try settings(for: broker))
        wait("silent") { link.status.link == .silent }
        XCTAssertEqual(broker.requests.count, 1)
        XCTAssertEqual(link.status.phase, .unknown)
        push(Reports.full(), to: broker, link)
        XCTAssertEqual(link.status.link, .online)
    }

    // MARK: The certificate

    func testAPrinterWithAnotherCertificateIsToldNothing() throws {
        let impostor = try broker(certificate: "printer-b")
        impostor.onFullStatusRequest(send: [Reports.full()])
        let remembered = try TestCertificate.named("printer-a").fingerprint
        let link = start(try settings(for: impostor, pin: remembered))
        wait("the fault") { link.status.link == .offline(.certificateChanged) }

        XCTAssertGreaterThanOrEqual(impostor.accepted, 1, "it was reached")
        XCTAssertEqual(impostor.applicationBytes, 0, "not one byte inside TLS: no login, so no access code")
        XCTAssertEqual(impostor.events, [])
        XCTAssertEqual(link.status.phase, .unknown)
        let fault = try XCTUnwrap(link.diagnostics.lastFault)
        XCTAssertTrue(fault.contains(remembered), fault)
        XCTAssertTrue(fault.contains(impostor.certificate.fingerprint), fault)
        // And it does not keep knocking.
        let knocks = impostor.accepted
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(impostor.accepted, knocks)
    }

    func testACertificateThatChangesWhileConnected() throws {
        let printer = try broker()
        printer.onFullStatusRequest(send: [Reports.full()])
        let impostor = try broker(certificate: "printer-b")
        impostor.onFullStatusRequest(send: [Reports.full(percent: 99)])
        // The same address answers with another certificate after the drop.
        let port = Port(printer.port)
        var options = quick
        options.dial = { target in
            var target = target
            target.port = port.value
            return try TLS.connect(target)
        }
        let link = start(try settings(for: printer), options)
        wait("online") { link.status.link == .online }

        port.value = impostor.port
        printer.dropClients()
        wait("the fault") { link.status.link == .offline(.certificateChanged) }
        XCTAssertEqual(impostor.applicationBytes, 0)
        XCTAssertEqual(impostor.events, [])
        XCTAssertEqual(link.status.progress, 0.46, "nothing the impostor says is shown")
    }

    func testNoRememberedCertificateMeansNoConnection() throws {
        let broker = try broker()
        let link = start(try settings(for: broker, remember: false))
        wait("the fault") { link.status.link == .offline(.certificateChanged) }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(broker.accepted, 0, "the engine never trusts on first use; only setup does, with the user watching")
        XCTAssertEqual(link.diagnostics.lastFault, "no certificate is remembered for it; run glancectl printer add")
    }

    // MARK: Several printers

    func testTheHubKeepsOneConnectionPerPrinterInTheSettingsOrder() throws {
        let first = try broker()
        first.onFullStatusRequest(send: [Reports.full()])
        let second = try broker(certificate: "printer-b")
        second.onFullStatusRequest(send: [Reports.full(state: "FINISH", percent: 100, layer: 310, minutesLeft: 0)])
        let a = try settings(for: first, name: "X1C")
        let b = try settings(for: second, name: "P1S")
        var other = PrinterSettings(name: "Voron", host: "192.0.2.9", serial: "none", accessCode: "")
        other.kind = "klipper"

        let hub = PrinterHub(options: quick)
        defer { hub.stop() }
        hub.configure([a, other, b])
        wait("both online") { hub.printers().filter(\.isOnline).count == 2 }
        let list = hub.printers()
        XCTAssertEqual(list.map(\.name), ["X1C", "Voron", "P1S"])
        XCTAssertEqual(list.map(\.phase), [.printing, .unknown, .finished])
        XCTAssertEqual(list[1].link, .offline(.other("Glance does not know the printer kind \"klipper\"")))

        // Taking one away closes its connection and leaves the other alone.
        hub.configure([a])
        wait("the goodbye") { second.events.contains(.goodbye) }
        XCTAssertEqual(hub.printers().map(\.name), ["X1C"])
        XCTAssertEqual(first.logins.count, 1)
        XCTAssertFalse(first.events.contains(.goodbye))

        hub.configure([])
        wait("the other goodbye") { first.events.contains(.goodbye) }
        XCTAssertEqual(hub.printers(), [])
    }

    /// A port number two threads share.
    final class Port: @unchecked Sendable {
        private let lock = NSLock()
        private var number: Int
        init(_ number: Int) { self.number = number }
        var value: Int {
            get {
                lock.lock()
                defer { lock.unlock() }
                return number
            }
            set {
                lock.lock()
                number = newValue
                lock.unlock()
            }
        }
    }
}
#endif
