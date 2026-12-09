import Foundation
import XCTest

@testable import GlanceSerial

#if os(Windows)
final class FlasherTests: XCTestCase {
    func testNotOnWindows() throws {
        throw XCTSkip("runs the flasher against a simulated ROM on a pseudo-terminal; Windows has none without a virtual COM driver")
    }
}
#else
/// The flasher end to end over a real `SerialPort` on a pseudo-terminal, with
/// `SimulatedROM` playing the chip. This shows the flasher is consistent with
/// the simulator's reading of the protocol, not that it works on silicon.
final class FlasherTests: XCTestCase {
    private var pty: PseudoTerminal!
    private var rom: SimulatedROM!
    private var port: SerialPort!

    override func setUpWithError() throws {
        pty = try PseudoTerminal()
        rom = SimulatedROM(pty: pty)
        port = try SerialPort(path: pty.slavePath, options: .init(baudRate: 115_200))
    }

    override func tearDown() {
        port?.close()
        rom?.stop()
        Thread.sleep(forTimeInterval: 0.06)
    }

    private func options(_ change: (inout ESP32Flasher.Options) -> Void = { _ in }) -> ESP32Flasher.Options {
        var o = ESP32Flasher.Options()
        // A pty has no DTR/RTS; start as if BOOT had been held.
        o.before = .noReset
        o.after = .stayInBootloader
        o.connectAttempts = 2
        o.timeouts.command = 1
        o.timeouts.sync = 0.1
        o.compress = true
        change(&o)
        return o
    }

    private func assertFlashed(_ regions: [ESP32Flasher.Region], file: StaticString = #filePath, line: UInt = #line) {
        for region in regions {
            let got = rom.flashContents(at: Int(region.offset), count: region.data.count)
            XCTAssertTrue(got == [UInt8](region.data), String(format: "region at 0x%x differs", region.offset), file: file, line: line)
        }
        XCTAssertEqual(rom.violations, [], file: file, line: line)
    }

    private static let threeImages: [ESP32Flasher.Region] = [
        .init(offset: 0x1000, data: DeflateTests.firmwareLike(23_000, seed: 3)),
        .init(offset: 0x8000, data: Data((0..<3072).map { UInt8(truncatingIfNeeded: $0 * 31) })),
        .init(offset: 0x10000, data: DeflateTests.firmwareLike(180_000, seed: 4)),
    ]

    func testCompressedFlashOfBootloaderPartitionsAndApp() throws {
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options())
        let stages = Locked([FlashProgress]())
        flasher.onProgress = { p in stages.mutate { $0.append(p) } }
        let chip = try flasher.flash(Self.threeImages)
        flasher.finish()

        XCTAssertEqual(chip.description, "ESP32-D0WD-V3 (revision v3.1)")
        XCTAssertEqual(chip.macString, "24:0a:c4:12:34:56")
        assertFlashed(Self.threeImages)
        // The ROM gets a rate scaled by its crystal misestimate and lands on 921600.
        XCTAssertEqual(rom.requests.first { $0.command == .changeBaudRate }?.data.le32(at: 0), 910_080)
        XCTAssertEqual(Double(rom.currentBaud), 921_600, accuracy: 921_600 * 0.001, "ROM ends up at the host's rate")
        XCTAssertEqual(port.baudRate, 921_600, "host switched too")
        XCTAssertTrue(rom.requests.contains { $0.command == .flashDeflData })
        XCTAssertFalse(rom.requests.contains { $0.command == .flashData })
        XCTAssertEqual(rom.requests.filter { $0.command == .spiFlashMD5 }.count, 3)

        let progress = stages.current
        XCTAssertEqual(progress.last?.stage, .done)
        XCTAssertEqual(progress.last?.fraction, 1)
        let written = progress.filter { $0.stage == .writing }.map(\.bytesWritten)
        XCTAssertEqual(written, written.sorted(), "progress never goes backwards")
        XCTAssertEqual(written.last, Self.threeImages.reduce(0) { $0 + $1.data.count })
        XCTAssertGreaterThan(written.count, 20, "fine-grained enough for a progress bar")
    }

    func testUncompressedFlashPadsTheLastBlock() throws {
        rom.start()
        // 4 KB + 3 bytes: padded to 4 bytes for MD5, to 1 KB on the wire.
        let region = ESP32Flasher.Region(offset: 0x20000, data: Data((0..<4099).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) }))
        let flasher = ESP32Flasher(link: port, options: options { $0.compress = false; $0.transferBaudRate = nil })
        try flasher.flash([region])
        assertFlashed([region])
        let blocks = rom.requests.filter { $0.command == .flashData }
        XCTAssertEqual(blocks.count, 5)
        XCTAssertTrue(blocks.allSatisfy { $0.data.count == 16 + 1024 })
        XCTAssertEqual(rom.flashContents(at: 0x20000 + 4099, count: 1), [0xFF], "padding is erased-flash 0xFF")
        XCTAssertEqual(rom.currentBaud, 115_200)
    }

    func testDroppedByteWithAnErrorReplyIsRetried() throws {
        rom.faults = [.dropByteInDataPacket(index: 4, reply: true)]
        rom.start()
        let logs = Locked([String]())
        let flasher = ESP32Flasher(link: port, options: options())
        flasher.onLog = { line in logs.mutate { $0.append(line) } }
        try flasher.flash(Self.threeImages)
        assertFlashed(Self.threeImages)
        XCTAssertTrue(logs.current.contains { $0.contains("retrying") })
    }

    func testDroppedByteWithNoReplyTimesOutAndIsRetried() throws {
        rom.faults = [.dropByteInDataPacket(index: 2, reply: false)]
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options { $0.compress = false })
        let region = ESP32Flasher.Region(offset: 0x10000, data: DeflateTests.firmwareLike(8192))
        let start = Date()
        try flasher.flash([region])
        assertFlashed([region])
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.9, "waited out one command timeout")
    }

    func testBadChecksumIsRetried() throws {
        rom.faults = [.corruptDataPacket(index: 1)]
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options())
        try flasher.flash(Self.threeImages)
        assertFlashed(Self.threeImages)
    }

    func testBoardGoingSilentEndsInATimeout() throws {
        rom.faults = [.goSilentAfterDataPackets(3)]
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options())
        let start = Date()
        XCTAssertThrowsError(try flasher.flash(Self.threeImages)) { error in
            guard case .timeout(let command) = error as? FlashError else { return XCTFail("\(error)") }
            XCTAssertEqual(command, "FLASH_DEFL_DATA")
        }
        // Three attempts at one block, each bounded by the command timeout.
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    func testVerificationCatchesWrongFlashContents() throws {
        rom.faults = [.wrongMD5]
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options())
        XCTAssertThrowsError(try flasher.flash([Self.threeImages[1]])) { error in
            guard case .md5Mismatch(let offset, _, _) = error as? FlashError else { return XCTFail("\(error)") }
            XCTAssertEqual(offset, 0x8000)
        }
    }

    func testSyncSurvivesIgnoredAttempts() throws {
        rom.faults = [.ignoreSyncs(3)]
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options())
        XCTAssertEqual(try flasher.connect().macString, "24:0a:c4:12:34:56")
    }

    func testNothingAnsweringFailsWithNoSync() throws {
        // ROM not started: nobody answers.
        let flasher = ESP32Flasher(link: port, options: options())
        let logs = Locked([String]())
        flasher.onLog = { line in logs.mutate { $0.append(line) } }
        XCTAssertThrowsError(try flasher.connect()) { error in
            guard case .noSync(let attempts, _) = error as? FlashError else { return XCTFail("\(error)") }
            XCTAssertEqual(attempts, 2)
        }
    }

    func testResetIntoBootloaderOnAPortWithoutModemLinesStillConnects() throws {
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options { $0.before = .resetIntoBootloader; $0.after = .hardReset })
        let logs = Locked([String]())
        flasher.onLog = { line in logs.mutate { $0.append(line) } }
        try flasher.flash([Self.threeImages[1]])
        XCTAssertTrue(logs.current.contains { $0.contains("cannot drive DTR/RTS") })
        XCTAssertTrue(logs.current.contains { $0.contains("press EN") })
    }

    func testRefusesBadImages() throws {
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options())
        _ = try flasher.connect()
        let bad: [[ESP32Flasher.Region]] = [
            [],
            [.init(offset: 0x1001, data: Data([1]))],
            [.init(offset: 0x1000, data: Data(count: 0x2000)), .init(offset: 0x2000, data: Data([1]))],
            [.init(offset: 0x3FF000, data: Data(count: 0x2000))],
        ]
        for regions in bad {
            XCTAssertThrowsError(try flasher.write(regions)) { error in
                guard case .invalidImage = error as? FlashError else { return XCTFail("\(error)") }
            }
        }
    }

    func testDisconnectDuringFlashIsReported() throws {
        rom.faults = [.goSilentAfterDataPackets(2)]
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options { $0.timeouts.command = 5 })
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { [pty] in pty?.closeMaster() }
        XCTAssertThrowsError(try flasher.flash(Self.threeImages)) { error in
            guard case .disconnected = error as? FlashError else { return XCTFail("\(error)") }
        }
    }

    func testCancel() throws {
        rom.responseDelay = 0.005
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options())
        flasher.onProgress = { p in if p.stage == .writing && p.bytesWritten > 50_000 { flasher.cancel() } }
        XCTAssertThrowsError(try flasher.flash(Self.threeImages)) { error in
            XCTAssertEqual(error as? FlashError, .cancelled)
        }
    }

    // MARK: Rates the link cannot carry

    /// The port with its reset line wired to the simulated chip (a
    /// pseudo-terminal has no DTR/RTS of its own).
    private final class ResetWiredLink: ESPLink {
        let port: SerialPort
        let reset: () -> Void
        init(port: SerialPort, reset: @escaping () -> Void) {
            self.port = port
            self.reset = reset
        }

        var onReceive: ((Data) -> Void)? {
            get { port.onReceive }
            set { port.onReceive = newValue }
        }
        var onClose: ((Error?) -> Void)? {
            get { port.onClose }
            set { port.onClose = newValue }
        }
        var baudRate: Int { port.baudRate }
        func write(_ data: Data) { port.write(data) }
        func close() { port.close() }
        func setBaudRate(_ rate: Int) throws { try port.setBaudRate(rate) }
        // EN is low only while RTS alone is asserted.
        func setModemLines(dtr: Bool, rts: Bool) throws { if rts && !dtr { reset() } }
        func discardInput() { port.discardInput() }
    }

    /// A board as Windows sees it: the reset lines never get the chip into
    /// its loader, and until then the Glance firmware, not the ROM, has the
    /// line. Asked for a full reset while DTR holds GPIO0 low, it restarts
    /// into the loader.
    private final class FirmwareFirstLink: ESPLink {
        let port: SerialPort
        let request: [UInt8]
        let reset: () -> Void
        private let lock = NSLock()
        private var dtr = false, rts = false, inLoader = false
        private(set) var heard: [(baud: Int, dtr: Bool, rts: Bool)] = []
        init(port: SerialPort, request: [UInt8], reset: @escaping () -> Void) {
            self.port = port
            self.request = request
            self.reset = reset
        }

        var onReceive: ((Data) -> Void)? {
            get { port.onReceive }
            set { port.onReceive = newValue }
        }
        var onClose: ((Error?) -> Void)? {
            get { port.onClose }
            set { port.onClose = newValue }
        }
        var baudRate: Int { port.baudRate }
        func write(_ data: Data) {
            let (loader, lines) = lock.withLock { (inLoader, (dtr, rts)) }
            if loader { return port.write(data) }
            guard Array(data) == request else { return }
            lock.withLock { heard.append((port.baudRate, lines.0, lines.1)) }
            if lines.0 && !lines.1 {
                lock.withLock { inLoader = true }
                reset()
            }
        }
        func close() { port.close() }
        func setBaudRate(_ rate: Int) throws { try port.setBaudRate(rate) }
        func setModemLines(dtr: Bool, rts: Bool) throws { lock.withLock { self.dtr = dtr; self.rts = rts } }
        func discardInput() { port.discardInput() }
    }

    func testTheFirmwareIsAskedForTheLoaderWhereResetLinesFail() throws {
        rom.start()
        let request: [UInt8] = [0, 0x03, 0x0A, 0x01, 0x42, 0x42, 0]
        let link = FirmwareFirstLink(port: port, request: request) { [rom] in rom?.reset() }
        let flasher = ESP32Flasher(link: link, options: options {
            $0.before = .resetIntoBootloader
            $0.downloadRequest = request
        })
        let logs = Locked([String]())
        flasher.onLog = { line in logs.mutate { $0.append(line) } }
        try flasher.flash([Self.threeImages[1]])
        flasher.finish()

        assertFlashed([Self.threeImages[1]])
        XCTAssertEqual(link.heard.count, 1, "asked once")
        XCTAssertEqual(link.heard.first?.baud, 921_600, "at the firmware's base rate")
        XCTAssertEqual(link.heard.first?.dtr, true, "with GPIO0 held low")
        XCTAssertEqual(link.heard.first?.rts, false, "and EN left alone")
        XCTAssertTrue(logs.current.contains("The firmware restarted the chip into its loader"), "\(logs.current)")
    }

    private func resettableFlasher(_ change: (inout ESP32Flasher.Options) -> Void = { _ in }) -> (ESP32Flasher, Locked<[String]>) {
        let link = ResetWiredLink(port: port) { [rom] in rom?.reset() }
        let flasher = ESP32Flasher(link: link, options: options {
            $0.before = .resetIntoBootloader
            $0.timeouts.rateCheck = 0.1
            change(&$0)
        })
        let logs = Locked([String]())
        flasher.onLog = { line in logs.mutate { $0.append(line) } }
        return (flasher, logs)
    }

    private var baudChanges: [Int] {
        rom.requests.filter { $0.command == .changeBaudRate }.map { Int($0.data.le32(at: 0)) }
    }

    /// What a CH340 under macOS did on 2026-12-08: fine at 115200, silent
    /// after the switch to 921600. The flasher notices before writing
    /// anything and uses the next rate down.
    func testARateTheBoardDoesNotAnswerAtIsSteppedDownFrom() throws {
        rom.faults = [.deafAbove(500_000)]
        rom.start()
        let (flasher, logs) = resettableFlasher()
        try flasher.flash(Self.threeImages)
        flasher.finish()

        assertFlashed(Self.threeImages)
        XCTAssertEqual(port.baudRate, 460_800)
        XCTAssertEqual(Double(rom.currentBaud), 460_800, accuracy: 460_800 * 0.001)
        XCTAssertEqual(baudChanges.count, 2, "921600, then 460800")
        XCTAssertEqual(rom.resetCount, 2, "once to connect, once to get the chip back")
        XCTAssertTrue(logs.current.contains { $0.contains("No answer at 921600 baud") && $0.contains("460800") }, "\(logs.current)")
        XCTAssertTrue(logs.current.contains("Switched to 460800 baud"))
        XCTAssertFalse(logs.current.contains("Switched to 921600 baud"))
    }

    func testWhenNoFasterRateWorksTheConnectRateIsUsed() throws {
        rom.faults = [.deafAbove(115_200)]
        rom.start()
        let (flasher, logs) = resettableFlasher()
        try flasher.flash([Self.threeImages[1]])
        flasher.finish()

        assertFlashed([Self.threeImages[1]])
        XCTAssertEqual(port.baudRate, 115_200)
        XCTAssertEqual(rom.currentBaud, 115_200)
        XCTAssertEqual(baudChanges.count, 3, "921600, 460800 and 230400 were each tried once")
        XCTAssertTrue(logs.current.contains { $0.contains("No answer at 230400 baud") && $0.contains("to use 115200") }, "\(logs.current)")
    }

    /// The rate passes the check but a long transfer does not survive it:
    /// the whole job starts again one rate lower.
    func testATransferThatFailsAtAFastRateIsRepeatedSlower() throws {
        rom.faults = [.dataLostAbove(500_000)]
        rom.start()
        let (flasher, logs) = resettableFlasher { $0.timeouts.command = 0.2; $0.blockAttempts = 2 }
        try flasher.flash([Self.threeImages[0], Self.threeImages[1]])
        flasher.finish()

        assertFlashed([Self.threeImages[0], Self.threeImages[1]])
        XCTAssertEqual(port.baudRate, 460_800)
        XCTAssertTrue(logs.current.contains { $0.contains("failed at 921600 baud") }, "\(logs.current)")
        XCTAssertEqual(logs.current.filter { $0 == "Connected to the ROM bootloader" }.count, 2)
    }

    /// With no reset line (BOOT held by hand) a chip lost at a fast rate
    /// cannot be fetched back; the error says what to do.
    func testADeadRateWithoutAResetLineIsExplained() throws {
        rom.faults = [.deafAbove(500_000)]
        rom.start()
        let flasher = ESP32Flasher(link: port, options: options { $0.timeouts.rateCheck = 0.1 })
        XCTAssertThrowsError(try flasher.flash([Self.threeImages[1]])) { error in
            guard case .noSync(_, let hint) = error as? FlashError else { return XCTFail("\(error)") }
            XCTAssertTrue(hint?.contains("921600") == true && hint?.contains("lower speed") == true, "\(hint ?? "nil")")
        }
        XCTAssertEqual(rom.flashContents(at: 0x8000, count: 16), [UInt8](repeating: 0xFF, count: 16), "nothing was written")
    }

    func testASlowerFirstRateSkipsTheFasterFallbacks() throws {
        rom.start()
        let (flasher, _) = resettableFlasher { $0.transferBaudRate = 230_400 }
        try flasher.flash([Self.threeImages[1]])
        XCTAssertEqual(port.baudRate, 230_400)
        XCTAssertEqual(baudChanges.count, 1)
    }

    /// A job that fails leaves the bootloader, so firmware that was there
    /// before runs again without anyone pressing RST.
    func testAFailedJobResetsTheBoardOutOfTheBootloader() throws {
        rom.faults = [.wrongMD5]
        rom.start()
        let (flasher, logs) = resettableFlasher { $0.transferBaudRate = nil; $0.after = .hardReset }
        XCTAssertThrowsError(try flasher.flash([Self.threeImages[1]])) { error in
            guard case .md5Mismatch = error as? FlashError else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(rom.resetCount, 2, "into the bootloader, and out again after the failure")
        XCTAssertTrue(logs.current.contains { $0.contains("out of the bootloader") }, "\(logs.current)")
    }
}
#endif
