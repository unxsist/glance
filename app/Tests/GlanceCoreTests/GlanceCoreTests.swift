import Foundation
import XCTest

@testable import GlanceCore

final class SerialPortsTests: XCTestCase {
    func testListsCalloutDevicesWithBoardsFirst() throws {
        let dir = try makeTempDirectory()
        for name in ["cu.Bluetooth-Incoming-Port", "cu.usbserial-1420", "tty.usbserial-1420", "cu.wchusbserial14230", "null"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: nil)
        }

        let ports = SerialPorts.list(devDirectory: dir.path)

        XCTAssertEqual(ports.map(\.name), ["usbserial-1420", "wchusbserial14230", "Bluetooth-Incoming-Port"])
        XCTAssertEqual(ports.map(\.likelyBoard), [true, true, false])
        XCTAssertEqual(ports.first?.path, dir.appendingPathComponent("cu.usbserial-1420").path)
    }

    func testMissingDirectoryGivesNoPorts() {
        XCTAssertEqual(SerialPorts.list(devDirectory: "/nonexistent-glance-dev"), [])
    }
}

final class FormatTests: XCTestCase {
    func testTokens() {
        XCTAssertEqual(Format.tokens(0), "0")
        XCTAssertEqual(Format.tokens(999), "999")
        XCTAssertEqual(Format.tokens(1_000), "1k")
        XCTAssertEqual(Format.tokens(12_340), "12.3k")
        XCTAssertEqual(Format.tokens(999_949), "999.9k")
        XCTAssertEqual(Format.tokens(999_950), "1M")
        XCTAssertEqual(Format.tokens(4_500_000), "4.5M")
    }

    func testCost() {
        XCTAssertEqual(Format.cost(0), "$0.00")
        XCTAssertEqual(Format.cost(1.254), "$1.25")
        XCTAssertEqual(Format.cost(12.54), "$12.5")
        XCTAssertEqual(Format.cost(340.4), "$340")
    }
}

// MARK: - Helpers

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("glance-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}
