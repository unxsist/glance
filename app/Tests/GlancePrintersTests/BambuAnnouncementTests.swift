import Foundation
import XCTest

@testable import GlancePrinters

/// What a printer says about itself on the network, and listening for it.
/// The datagrams are written here; nothing listens on the real ports and
/// nothing leaves this computer.
final class BambuAnnouncementTests: XCTestCase {
    func datagram(_ lines: [String], ending: String = "\r\n") -> [UInt8] {
        Array((lines.joined(separator: ending) + ending + ending).utf8)
    }

    let p1s = [
        "NOTIFY * HTTP/1.1", "HOST: 239.255.255.250:1900", "Server: UPnP/1.0", "Location: 192.0.2.50",
        "NT: urn:bambulab-com:device:3dprinter:1", "USN: 01P00A000000002", "Cache-Control: max-age=1800",
        "DevModel.bambu.com: C12", "DevName.bambu.com: Workshop P1S", "DevSignal.bambu.com: -45",
        "DevConnect.bambu.com: lan", "DevBind.bambu.com: free",
    ]

    func testAPrintersAnnouncement() throws {
        let a = try XCTUnwrap(BambuAnnouncement.parse(datagram(p1s)))
        XCTAssertEqual(a, BambuAnnouncement(serial: "01P00A000000002", host: "192.0.2.50", modelCode: "C12", name: "Workshop P1S"))
        XCTAssertEqual(a.model, "P1S")
        XCTAssertEqual(a.suggestedName, "Workshop P1S")
        // Line endings and header case as other firmware might send them.
        XCTAssertEqual(BambuAnnouncement.parse(datagram(p1s.map { $0.lowercased().replacingOccurrences(of: "workshop p1s", with: "Workshop P1S").replacingOccurrences(of: "c12", with: "C12").replacingOccurrences(of: "01p00a", with: "01P00A") }, ending: "\n")), a)
    }

    func testModelsInWords() {
        func model(_ code: String?) -> BambuAnnouncement { BambuAnnouncement(serial: "01S00A000000000", host: "192.0.2.50", modelCode: code, name: nil) }
        XCTAssertEqual(model("3DPrinter-X1-Carbon").model, "X1 Carbon")
        XCTAssertEqual(model("3DPrinter-X1-Carbon").suggestedName, "X1 Carbon")
        XCTAssertEqual(model("N1").model, "A1 mini")
        XCTAssertEqual(model("N2S").model, "A1")
        XCTAssertEqual(model("C11").model, "P1P")
        XCTAssertEqual(model("C13").model, "X1E")
        XCTAssertEqual(model("Z9").model, "Z9", "a code this version does not know is shown as it is")
        XCTAssertNil(model(nil).model)
        XCTAssertEqual(model(nil).suggestedName, "Printer")
    }

    func testEverythingElseOnThosePortsIsIgnored() {
        // A router's UPnP notification.
        XCTAssertNil(BambuAnnouncement.parse(datagram([
            "NOTIFY * HTTP/1.1", "HOST: 239.255.255.250:1900", "NT: upnp:rootdevice", "USN: uuid:00000000-0000-0000-0000-000000000000::upnp:rootdevice",
            "LOCATION: http://192.0.2.1:5000/rootDesc.xml",
        ])))
        // Somebody searching.
        XCTAssertNil(BambuAnnouncement.parse(datagram(["M-SEARCH * HTTP/1.1", "ST: urn:bambulab-com:device:3dprinter:1", "MAN: \"ssdp:discover\""])))
        // The right type but no serial number, no address, or an address that is a link.
        XCTAssertNil(BambuAnnouncement.parse(datagram(p1s.filter { !$0.hasPrefix("USN") })))
        XCTAssertNil(BambuAnnouncement.parse(datagram(p1s.filter { !$0.hasPrefix("Location") })))
        XCTAssertNil(BambuAnnouncement.parse(datagram(p1s.map { $0.hasPrefix("Location") ? "Location: http://192.0.2.50/x?y=$(id)" : $0 })))
        XCTAssertNil(BambuAnnouncement.parse(datagram(p1s.map { $0.hasPrefix("USN") ? "USN: ../../x" : $0 })))
        XCTAssertNil(BambuAnnouncement.parse([]))
        XCTAssertNil(BambuAnnouncement.parse([0xFF, 0xFE, 0x00, 0x01]))
        XCTAssertNil(BambuAnnouncement.parse(Array("NOTIFY".utf8)))
    }

    func testListeningHearsEachPrinterOnce() throws {
        let x1 = [
            "NOTIFY * HTTP/1.1", "Location: 192.0.2.51", "NT: urn:bambulab-com:device:3dprinter:1", "USN: 01S00A000000000",
            "DevModel.bambu.com: 3DPrinter-X1-Carbon", "DevName.bambu.com: X1C",
        ]
        // Not the printers' ports: those may be in use, and the test must
        // hear nothing but itself.
        var heard: [BambuAnnouncement] = []
        var problems: [String] = []
        for _ in 0..<5 {
            let port = UInt16.random(in: 42000...59000)
            problems = []
            let sender = Thread { [self] in
                for _ in 0..<12 {
                    Thread.sleep(forTimeInterval: 0.05)
                    TestSockets.sendDatagram(datagram(p1s), toLoopbackPort: port)
                    TestSockets.sendDatagram(Array("NOTIFY * HTTP/1.1\r\nNT: upnp:rootdevice\r\n\r\n".utf8), toLoopbackPort: port)
                    TestSockets.sendDatagram(datagram(x1), toLoopbackPort: port)
                }
            }
            sender.start()
            heard = BambuDiscovery.listen(seconds: 0.8, ports: [port], problems: &problems)
            if problems.isEmpty { break }
        }
        XCTAssertEqual(problems, [])
        XCTAssertEqual(heard.map(\.serial).sorted(), ["01P00A000000002", "01S00A000000000"])
        XCTAssertEqual(heard.first { $0.serial == "01S00A000000000" }?.suggestedName, "X1C")
    }

    func testAPortThatCannotBeHadIsAProblemNotACrash() {
        var problems: [String] = []
        // Port 1 needs privileges nobody runs tests with (macOS lets anyone have it).
        let heard = BambuDiscovery.listen(seconds: 0.1, ports: [1], problems: &problems)
        XCTAssertEqual(heard, [])
        #if os(Linux)
        if getuid() != 0 { XCTAssertEqual(problems, ["could not listen on UDP port 1"]) }
        #endif
    }
}
