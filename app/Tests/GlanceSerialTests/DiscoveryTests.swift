import Foundation
import XCTest

@testable import GlanceSerial

final class DiscoveryTests: XCTestCase {
    func testBridgeClassification() {
        XCTAssertEqual(SerialBridge.classify(vendorID: 0x1A86, productID: 0x7523), .ch340)
        XCTAssertEqual(SerialBridge.classify(vendorID: 0x1A86, productID: 0x55D4), .ch9102)
        XCTAssertEqual(SerialBridge.classify(vendorID: 0x10C4, productID: 0xEA60), .cp210x)
        XCTAssertEqual(SerialBridge.classify(vendorID: 0x0403, productID: 0x6001), .ftdi)
        XCTAssertEqual(SerialBridge.classify(vendorID: 0x303A, productID: 0x1001), .espressifUSBJTAG)
        XCTAssertEqual(SerialBridge.classify(vendorID: 0x303A, productID: 0x0002), .espressifCDC)
        XCTAssertEqual(SerialBridge.classify(vendorID: 0x2341, productID: 0x0043), .otherUSB)
        XCTAssertEqual(SerialBridge.ch340.boardLikelihood, .glanceBoard)
        XCTAssertEqual(SerialBridge.cp210x.boardLikelihood, .esp32Board)
    }

    func testMacNamesWithoutUSBDetailsAreOnlyHints() {
        let wch = SerialDevice(path: "/dev/cu.wchusbserial1420", usb: nil)
        XCTAssertEqual(wch.name, "wchusbserial1420")
        XCTAssertEqual(wch.bridge, .ch340)
        XCTAssertEqual(wch.likelihood, .possible)
        XCTAssertEqual(SerialDevice(path: "/dev/cu.Bluetooth-Incoming-Port", usb: nil).likelihood, .unlikely)
        XCTAssertEqual(SerialDevice(path: "/dev/cu.usbserial-1420", usb: nil).likelihood, .possible)
    }

    func testStableKeyPrefersSerialThenLocation() {
        let ch340 = SerialDevice(path: "/dev/cu.usbserial-1420", usb: USBIdentity(vendorID: 0x1A86, productID: 0x7523, location: "0x01420000"))
        XCTAssertEqual(ch340.stableKey, "1a86:7523/loc:0x01420000")
        let cp = SerialDevice(path: "/dev/cu.usbserial-0001", usb: USBIdentity(vendorID: 0x10C4, productID: 0xEA60, serialNumber: "0001", location: "0x1"))
        XCTAssertEqual(cp.stableKey, "10c4:ea60/sn:0001")
    }

    // MARK: sysfs fixture

    /// Builds a sysfs-shaped tree like a Linux box with a CH340 board, a CP2102
    /// board, an ESP32-S3 on its USB-JTAG port, a built-in UART and a
    /// virtual console.
    private func makeSysfs() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("glance-sysfs-\(UUID().uuidString)")
        let fm = FileManager.default
        func dir(_ path: String) throws { try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true) }
        func file(_ path: String, _ text: String) throws { try (text + "\n").write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8) }
        func link(_ path: String, to target: String) throws {
            try fm.createSymbolicLink(atPath: root.appendingPathComponent(path).path, withDestinationPath: target)
        }
        let usb = "devices/pci0000:00/0000:00:14.0/usb1"

        // CH340 (usb-serial driver): tty device sits below the interface.
        try dir("\(usb)/1-2/1-2:1.0/ttyUSB0")
        try file("\(usb)/1-2/idVendor", "1a86")
        try file("\(usb)/1-2/idProduct", "7523")
        try file("\(usb)/1-2/product", "USB Serial")
        try dir("class/tty/ttyUSB0")
        try link("class/tty/ttyUSB0/device", to: root.appendingPathComponent("\(usb)/1-2/1-2:1.0/ttyUSB0").path)

        // CP2102 behind a hub.
        try dir("\(usb)/1-3/1-3.4/1-3.4:1.0/ttyUSB1")
        try file("\(usb)/1-3/1-3.4/idVendor", "10c4")
        try file("\(usb)/1-3/1-3.4/idProduct", "ea60")
        try file("\(usb)/1-3/1-3.4/serial", "0001")
        try file("\(usb)/1-3/1-3.4/manufacturer", "Silicon Labs")
        try file("\(usb)/1-3/1-3.4/product", "CP2102 USB to UART Bridge Controller")
        try dir("class/tty/ttyUSB1")
        try link("class/tty/ttyUSB1/device", to: root.appendingPathComponent("\(usb)/1-3/1-3.4/1-3.4:1.0/ttyUSB1").path)

        // ESP32-S3 USB-Serial/JTAG (cdc_acm): device is the interface itself.
        try dir("\(usb)/1-5/1-5:1.0")
        try file("\(usb)/1-5/idVendor", "303a")
        try file("\(usb)/1-5/idProduct", "1001")
        try file("\(usb)/1-5/serial", "F4:12:FA:00:11:22")
        try dir("class/tty/ttyACM0")
        try link("class/tty/ttyACM0/device", to: root.appendingPathComponent("\(usb)/1-5/1-5:1.0").path)

        // Built-in UART and a console: not USB, skipped.
        try dir("devices/platform/serial8250/tty/ttyS0")
        try dir("class/tty/ttyS0")
        try link("class/tty/ttyS0/device", to: root.appendingPathComponent("devices/platform/serial8250").path)
        try dir("class/tty/tty1")
        return root
    }

    func testSysfsListingClassifiesAndOrders() throws {

        #if os(Windows)

        throw XCTSkip("builds a Linux sysfs tree, whose names hold colons that Windows file names cannot")

        #else
        let root = try makeSysfs()
        defer { try? FileManager.default.removeItem(at: root) }
        let devices = SerialDevice.sortedForDisplay(SerialDiscovery.listSysfs(sysRoot: root.path, devRoot: "/dev"))
        XCTAssertEqual(devices.map(\.path), ["/dev/ttyUSB0", "/dev/ttyACM0", "/dev/ttyUSB1"])

        let ch340 = devices[0]
        XCTAssertEqual(ch340.bridge, .ch340)
        XCTAssertEqual(ch340.likelihood, .glanceBoard)
        XCTAssertEqual(ch340.usb, USBIdentity(vendorID: 0x1A86, productID: 0x7523, product: "USB Serial", location: "1-2"))
        XCTAssertTrue(ch340.isLikelyBoard)

        let cp = devices[2]
        XCTAssertEqual(cp.bridge, .cp210x)
        XCTAssertEqual(cp.usb?.serialNumber, "0001")
        XCTAssertEqual(cp.usb?.manufacturer, "Silicon Labs")
        XCTAssertEqual(cp.usb?.location, "1-3.4")

        XCTAssertEqual(devices[1].bridge, .espressifUSBJTAG)

        #endif

    }

    func testRealSysfsDoesNotCrash() {
        // Whatever this machine has; on the dev box usually nothing, on a
        // Windows runner a COM port without USB behind it.
        for device in SerialDiscovery.list() {
            #if os(Windows)
            XCTAssertTrue(device.path.hasPrefix("COM") && Int(device.path.dropFirst(3)) != nil, device.path)
            #else
            XCTAssertTrue(device.path.hasPrefix("/dev/"), device.path)
            #endif
        }
    }

    // MARK: Hot-plug

    func testChangesBetweenScans() {
        let a = SerialDevice(path: "/dev/ttyUSB0", usb: USBIdentity(vendorID: 0x1A86, productID: 0x7523, location: "1-2"))
        let b = SerialDevice(path: "/dev/ttyUSB1", usb: USBIdentity(vendorID: 0x10C4, productID: 0xEA60))
        let aSwapped = SerialDevice(path: "/dev/ttyUSB0", usb: USBIdentity(vendorID: 0x10C4, productID: 0xEA60))
        XCTAssertEqual(PortChanges.between([], [a]), PortChanges(added: [a], removed: []))
        XCTAssertEqual(PortChanges.between([a, b], [b]), PortChanges(added: [], removed: [a]))
        XCTAssertTrue(PortChanges.between([a, b], [b, a]).isEmpty)
        XCTAssertEqual(PortChanges.between([a], [aSwapped]), PortChanges(added: [aSwapped], removed: [a]))
    }

    func testWatcherReportsPlugAndUnplug() {
        let board = SerialDevice(path: "/dev/ttyUSB0", usb: USBIdentity(vendorID: 0x1A86, productID: 0x7523))
        let present = Locked([SerialDevice]())
        let watcher = PortWatcher(interval: 0.05, lister: { present.current })
        let seen = Locked([PortChanges]())
        watcher.onChange = { changes, _ in seen.mutate { $0.append(changes) } }
        watcher.start()
        defer { watcher.stop() }

        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertTrue(seen.current.isEmpty, "nothing plugged in, nothing reported")
        present.mutate { $0 = [board] }
        XCTAssertTrue(eventually(timeout: 2) { seen.current.count == 1 })
        XCTAssertEqual(seen.current.last?.added, [board])
        XCTAssertEqual(watcher.devices, [board])
        present.mutate { $0 = [] }
        XCTAssertTrue(eventually(timeout: 2) { seen.current.count == 2 })
        XCTAssertEqual(seen.current.last?.removed, [board])
    }
}
