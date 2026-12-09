import Foundation
import XCTest

@testable import GlanceSerial

#if canImport(Glibc)
import Glibc
#endif

#if os(Windows)
/// Windows has no pseudo-terminals to stand in for a COM port (that takes a
/// virtual COM driver such as com0com); what runs here needs no port.
final class SerialPortTests: XCTestCase {
    func testPseudoTerminalTestsNeedPOSIX() throws {
        throw XCTSkip("needs pseudo-terminals standing in for the serial port; Windows has none without a virtual COM driver")
    }

    func testMissingDeviceFailsToOpen() {
        XCTAssertThrowsError(try SerialPort(path: "COM250")) { error in
            guard case .open(_, let e) = error as? SerialPortError else { return XCTFail("\(error)") }
            XCTAssertEqual(e, 2, "ERROR_FILE_NOT_FOUND")
        }
    }
}
#else
/// `SerialPort` against pseudo-terminal pairs: the port opens the slave like
/// a USB device node, the test plays the board on the master.
final class SerialPortTests: XCTestCase {
    private func open(_ pty: PseudoTerminal, baud: Int = 921_600) throws -> SerialPort {
        try SerialPort(path: pty.slavePath, options: .init(baudRate: baud))
    }

    func testBytesFlowBothWays() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        defer { port.close() }
        let received = Locked(Data())
        port.onReceive = { data in received.mutate { $0.append(data) } }

        port.write(Data("hello board".utf8))
        XCTAssertEqual(pty.read(count: 11, timeout: 2), Data("hello board".utf8))

        pty.write(Data([0x00, 0xC0, 0xDB, 0xFF, 0x0A, 0x0D]))
        XCTAssertTrue(eventually { received.current.count == 6 })
        // Raw mode: no CR/LF translation, no special characters.
        XCTAssertEqual(received.current, Data([0x00, 0xC0, 0xDB, 0xFF, 0x0A, 0x0D]))
    }

    func testLargeWriteNeverBlocksAndArrivesIntact() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        defer { port.close() }
        // Far more than the pty buffer holds, so the port must handle short
        // writes and EAGAIN while the reader is slow.
        var payload = [UInt8](repeating: 0, count: 2 * 1024 * 1024)
        var x: UInt32 = 12345
        for i in payload.indices {
            x = x &* 1_103_515_245 &+ 12345
            payload[i] = UInt8(truncatingIfNeeded: x >> 16)
        }
        let start = Date()
        for chunk in stride(from: 0, to: payload.count, by: 100_000) {
            port.write(Data(payload[chunk..<min(chunk + 100_000, payload.count)]))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "write() must only queue")
        XCTAssertGreaterThan(port.pendingWriteCount, 0, "the pty cannot have taken 2 MB already")

        var got = Data()
        let deadline = Date().addingTimeInterval(20)
        while got.count < payload.count, Date() < deadline {
            guard let chunk = pty.read(timeout: 0.2) else { break }
            got.append(chunk)
            // A slow reader: let the buffer fill up now and then.
            if got.count % 7 == 0 { Thread.sleep(forTimeInterval: 0.001) }
        }
        XCTAssertEqual(got.count, payload.count)
        XCTAssertTrue(got == Data(payload), "bytes reordered or corrupted")
        XCTAssertTrue(eventually { port.pendingWriteCount == 0 })
    }

    func testReadsInSmallPiecesReassembleInOrder() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        defer { port.close() }
        let received = Locked([Data]())
        port.onReceive = { data in received.mutate { $0.append(data) } }

        var expected = Data()
        for i in 0..<200 {
            let piece = Data((0..<(i % 7 + 1)).map { UInt8(truncatingIfNeeded: i &+ $0) })
            expected.append(piece)
            pty.write(piece)
            if i % 20 == 0 { Thread.sleep(forTimeInterval: 0.005) }
        }
        XCTAssertTrue(eventually { received.current.reduce(0) { $0 + $1.count } == expected.count })
        XCTAssertEqual(received.current.reduce(Data(), +), expected)
        XCTAssertGreaterThan(received.current.count, 1, "expected several partial reads")
    }

    func testBytesArrivingBeforeAHandlerAreKept() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        defer { port.close() }
        pty.write(Data("early".utf8))
        Thread.sleep(forTimeInterval: 0.2)
        let received = Locked(Data())
        port.onReceive = { data in received.mutate { $0.append(data) } }
        pty.write(Data(" late".utf8))
        XCTAssertTrue(eventually { received.current.count == 10 })
        XCTAssertEqual(String(decoding: received.current, as: UTF8.self), "early late")
    }

    func testCloseFromOurSide() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        let closes = Locked([String]())
        port.onClose = { error in closes.mutate { $0.append(error.map { "\($0)" } ?? "clean") } }
        port.write(Data("bye".utf8))
        // Queued bytes are drained before the descriptor closes. Read while
        // it closes: macOS (BSD ttys) throws away what the far end has not
        // read yet once the last descriptor is closed, so drained means read.
        let drained = Locked(Data())
        let reader = Thread { drained.mutate { $0 = pty.read(count: 3, timeout: 1) } }
        reader.start()
        port.close()
        XCTAssertFalse(port.isOpen)
        XCTAssertTrue(eventually(timeout: 2) { drained.current.count == 3 })
        XCTAssertEqual(drained.current, Data("bye".utf8))
        XCTAssertTrue(eventually { closes.current == ["clean"] })
        port.close()          // idempotent
        port.write(Data([1])) // dropped, no crash
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(closes.current, ["clean"], "onClose must fire exactly once")
        XCTAssertThrowsError(try port.setBaudRate(115_200)) { XCTAssertEqual($0 as? SerialPortError, .closed) }
        // The far end sees the hang-up.
        XCTAssertNil(pty.read(timeout: 1))
    }

    func testFarEndDisappearingIsReportedAsDisconnect() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        defer { port.close() }
        let closes = Locked([Error?]())
        let received = Locked(Data())
        port.onReceive = { data in received.mutate { $0.append(data) } }
        port.onClose = { error in closes.mutate { $0.append(error) } }

        pty.write(Data("last words".utf8))
        Thread.sleep(forTimeInterval: 0.1)
        pty.closeMaster()   // like pulling the USB cable
        XCTAssertTrue(eventually { closes.current.count == 1 })
        guard case .disconnected = closes.current.first as? SerialPortError else {
            return XCTFail("expected .disconnected, got \(String(describing: closes.current.first))")
        }
        XCTAssertEqual(String(decoding: received.current, as: UTF8.self), "last words", "data before the unplug must still arrive")
        XCTAssertFalse(port.isOpen)
        port.write(Data([1, 2, 3]))   // must not crash or block
    }

    func testCloseHandlerSetLateStillHearsAboutIt() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        pty.closeMaster()
        XCTAssertTrue(eventually { !port.isOpen })
        let closes = Locked(0)
        port.onClose = { _ in closes.mutate { $0 += 1 } }
        XCTAssertTrue(eventually { closes.current == 1 })
    }

    func testExclusiveAccess() throws {
        let pty = try PseudoTerminal()
        let first = try open(pty)
        defer { first.close() }
        guard getuid() != 0 else { throw XCTSkip("root ignores TIOCEXCL") }
        #if canImport(Darwin)
        // Checked on a macOS 27 CI runner: a pty slave accepts TIOCEXCL and
        // still lets the same user open it again. Real serial ports
        // (IOSerialBSDClient) enforce it; this needs hardware to test.
        throw XCTSkip("macOS pseudo-terminals accept TIOCEXCL but do not enforce it")
        #endif
        XCTAssertThrowsError(try open(pty)) { error in
            XCTAssertEqual(error as? SerialPortError, .busy(path: pty.slavePath))
        }
    }

    func testMissingDeviceFailsToOpen() {
        XCTAssertThrowsError(try SerialPort(path: "/dev/does-not-exist-glance")) { error in
            guard case .open(_, let e) = error as? SerialPortError else { return XCTFail("\(error)") }
            XCTAssertEqual(e, ENOENT)
        }
    }

    func testStandardAndNonStandardBaudRates() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty, baud: 115_200)
        defer { port.close() }
        XCTAssertEqual(port.driverBaudRate(), 115_200)
        for rate in [921_600, 2_000_000, 250_000, 1_234_567, 9600] {
            try port.setBaudRate(rate)
            XCTAssertEqual(port.baudRate, rate)
            XCTAssertEqual(port.driverBaudRate(), rate, "driver did not take \(rate)")
        }
        XCTAssertThrowsError(try port.setBaudRate(0))
    }

    func testModemLinesOnAPtyAreReportedAsUnsupported() throws {
        let pty = try PseudoTerminal()
        let port = try open(pty)
        defer { port.close() }
        do {
            try port.setModemLines(dtr: true, rts: false)
            // Some kernels do emulate them; then they must read back.
            XCTAssertEqual(try port.modemLines(), ModemLines(dtr: true, rts: false))
        } catch let error as SerialPortError {
            XCTAssertTrue(error.isModemControlUnsupported, "\(error)")
        }
    }
}
#endif

/// Reset sequences, checked step by step on a fake link.
final class ResetSequenceTests: XCTestCase {
    final class RecordingLink: ESPLink {
        var onReceive: ((Data) -> Void)?
        var onClose: ((Error?) -> Void)?
        var baudRate = 115_200
        var steps: [(ModemLines, Date)] = []
        func write(_ data: Data) {}
        func close() {}
        func setBaudRate(_ rate: Int) throws { baudRate = rate }
        func setModemLines(dtr: Bool, rts: Bool) throws { steps.append((ModemLines(dtr: dtr, rts: rts), Date())) }
        func discardInput() {}
    }

    /// EN is low only while RTS alone is asserted; GPIO0 is low only while DTR
    /// alone is asserted.
    private func pins(_ l: ModemLines) -> (en: Bool, gpio0: Bool) {
        (en: !(l.rts && !l.dtr), gpio0: !(l.dtr && !l.rts))
    }

    func testBootloaderSequenceMatchesEsptoolAndHoldsGPIO0LowAcrossTheENRise() throws {
        let link = RecordingLink()
        try ResetSequence.bootloader().run(on: link)
        XCTAssertEqual(link.steps.map(\.0), [
            ModemLines(dtr: false, rts: false), ModemLines(dtr: true, rts: true),
            ModemLines(dtr: false, rts: true), ModemLines(dtr: true, rts: false), ModemLines(dtr: false, rts: false),
        ])
        let states = link.steps.map { pins($0.0) }
        XCTAssertEqual(states[2].en, false, "chip held in reset")
        XCTAssertEqual(states[3].en, true)
        XCTAssertEqual(states[3].gpio0, false, "GPIO0 low as EN rises selects the bootloader")
        XCTAssertTrue(states[4].en && states[4].gpio0, "ends released")
        XCTAssertGreaterThanOrEqual(link.steps[3].1.timeIntervalSince(link.steps[2].1), 0.095)
        XCTAssertGreaterThanOrEqual(link.steps[4].1.timeIntervalSince(link.steps[3].1), 0.045)
    }

    func testRunFirmwareResetPulsesENWithGPIO0High() throws {
        let link = RecordingLink()
        try ResetSequence.runFirmware.run(on: link)
        let states = link.steps.map { pins($0.0) }
        XCTAssertEqual(states.map(\.en), [false, true])
        XCTAssertTrue(states.allSatisfy(\.gpio0), "GPIO0 must stay high or the chip boots the ROM loader")
    }

    func testIdleLinesDoNotReset() {
        XCTAssertTrue(pins(.idle).en && pins(.idle).gpio0)
        XCTAssertTrue(pins(ModemLines(dtr: true, rts: true)).en && pins(ModemLines(dtr: true, rts: true)).gpio0,
                      "both asserted (what drivers do on open) is harmless")
    }
}
