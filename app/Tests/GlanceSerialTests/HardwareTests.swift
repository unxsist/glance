import Foundation
import XCTest

@testable import GlanceSerial

/// Checks against a real board. Skipped unless `GLANCE_SERIAL_PORT` names a
/// port, e.g. on a Mac with a board plugged in:
///
///     GLANCE_SERIAL_PORT=/dev/cu.usbserial-1420 swift test --filter HardwareTests
///
/// `GLANCE_FLASH` additionally flashes, and is destructive: a comma-separated
/// list of `offset=path`, e.g. `0x1000=bootloader.bin,0x8000=partitions.bin,0x10000=app.bin`
/// or `0x0=merged.bin`. `GLANCE_FLASH_COMPRESS=1` uses compressed transfer.
/// See docs/serial.md.
final class HardwareTests: XCTestCase {
    private var portPath: String!

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["GLANCE_SERIAL_PORT"], !path.isEmpty else {
            throw XCTSkip("set GLANCE_SERIAL_PORT to run against a real board")
        }
        portPath = path
    }

    func testDiscoveryFindsTheBoard() {
        let devices = SerialDiscovery.list()
        for d in devices {
            print("\(d.path)  \(d.bridge.displayName)  \(d.usb?.vidPid ?? "-")  serial=\(d.usb?.serialNumber ?? "-")  location=\(d.usb?.location ?? "-")  \(d.likelihood)")
        }
        let match = devices.first { $0.path == portPath }
        XCTAssertNotNil(match, "\(portPath!) not listed")
        XCTAssertEqual(match?.likelihood, .glanceBoard, "expected a CH340")
    }

    /// Opening must not reset the board: a reset prints the ROM banner
    /// ("rst:0x1 ... boot:0x13") at 115200 within ~100 ms.
    func testOpeningDoesNotReset() throws {
        let port = try SerialPort(path: portPath, options: .init(baudRate: 115_200))
        defer { port.close() }
        let received = Locked(Data())
        port.onReceive = { data in received.mutate { $0.append(data) } }
        Thread.sleep(forTimeInterval: 1.5)
        let text = String(decoding: received.current, as: UTF8.self)
        print("received after open: \(text.debugDescription)")
        XCTAssertFalse(text.contains("rst:0x"), "opening the port reset the board")
    }

    /// Enters the bootloader, reads the chip and MAC, then restarts the
    /// firmware. Writes nothing.
    func testConnectReadsChipAndResetsBack() throws {
        let port = try SerialPort(path: portPath, options: .init(baudRate: 115_200))
        defer { port.close() }
        var options = ESP32Flasher.Options()
        options.transferBaudRate = 921_600
        let flasher = ESP32Flasher(link: port, options: options)
        flasher.onLog = { print("flasher: \($0)") }
        if ProcessInfo.processInfo.environment["GLANCE_TRACE"] != nil { flasher.onTrace = { print($0) } }
        let chip = try flasher.connect()
        print("chip: \(chip.description), MAC \(chip.macString)")
        XCTAssertTrue(chip.description.hasPrefix("ESP32"))
        XCTAssertEqual(port.baudRate, 921_600)
        try flasher.resetAfter()
        flasher.finish()
    }

    func testFlash() throws {
        guard let spec = ProcessInfo.processInfo.environment["GLANCE_FLASH"], !spec.isEmpty else {
            throw XCTSkip("set GLANCE_FLASH to flash (destructive)")
        }
        let regions = try spec.split(separator: ",").map { item -> ESP32Flasher.Region in
            let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let offset = UInt32(parts[0].replacingOccurrences(of: "0x", with: ""), radix: 16) else {
                throw XCTSkip("bad GLANCE_FLASH item \(item)")
            }
            return .init(offset: offset, data: try Data(contentsOf: URL(fileURLWithPath: parts[1])))
        }
        var options = ESP32Flasher.Options()
        options.compress = ProcessInfo.processInfo.environment["GLANCE_FLASH_COMPRESS"] == "1"
        var lastPercent = -1
        let start = Date()
        let chip = try ESP32Flasher.flash(portPath: portPath, regions: regions, options: options, progress: { p in
            let percent = Int(p.fraction * 100)
            if percent != lastPercent { lastPercent = percent; print("\(p.stage) \(percent)%") }
        }, log: { print("flasher: \($0)") })
        print("flashed \(chip.description) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
    }
}
