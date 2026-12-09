import Foundation

/// Why flashing failed.
public enum FlashError: Error, Equatable, CustomStringConvertible {
    /// The ROM bootloader never answered SYNC.
    case noSync(attempts: Int, hint: String?)
    /// Something answered, but it is not an ESP32.
    case wrongChip(magic: UInt32)
    case timeout(command: String)
    case rom(ESPROMError)
    case badResponse(command: String, detail: String)
    case invalidImage(String)
    case md5Mismatch(offset: UInt32, expected: String, actual: String)
    case disconnected(String?)
    case serial(String)
    case cancelled

    public var description: String {
        switch self {
        case let .noSync(attempts, hint):
            return "No answer from the ESP32 bootloader after \(attempts) attempts." + (hint.map { " \($0)" } ?? "")
        case let .wrongChip(magic): return String(format: "This is not an ESP32 (chip magic 0x%08x).", magic)
        case let .timeout(command): return "The board stopped answering (\(command) timed out)."
        case let .rom(error): return "The bootloader reported an error: \(error)."
        case let .badResponse(command, detail): return "Unexpected answer to \(command): \(detail)."
        case let .invalidImage(why): return "Cannot flash this image: \(why)."
        case let .md5Mismatch(offset, expected, actual):
            return String(format: "Verification failed at 0x%x: flash MD5 %@, expected %@.", offset, actual, expected)
        case let .disconnected(why): return "The board was disconnected" + (why.map { " (\($0))." } ?? ".")
        case let .serial(why): return why
        case .cancelled: return "Flashing was cancelled."
        }
    }

    /// True for errors where sending the same packet again might help.
    var isRetryable: Bool {
        switch self {
        case .timeout, .rom, .badResponse: return true
        default: return false
        }
    }
}

/// What the flasher read from the chip.
public struct ChipInfo: Equatable, Sendable {
    /// e.g. "ESP32-D0WD-V3 (revision v3.1)".
    public var description: String
    /// Base MAC address, six bytes.
    public var mac: [UInt8]
    public var macString: String { mac.map { String(format: "%02x", $0) }.joined(separator: ":") }
}

/// Where the flasher is. `fraction` is 0...1 over the whole job.
public struct FlashProgress: Equatable, Sendable {
    public enum Stage: String, Sendable {
        case connecting, changingBaud, erasing, writing, verifying, resetting, done
    }

    public var stage: Stage
    /// Image bytes written to flash so far (uncompressed), over all regions.
    public var bytesWritten: Int
    public var totalBytes: Int
    /// Index of the region being written, and how many there are.
    public var region: Int
    public var regionCount: Int

    public var fraction: Double {
        switch stage {
        case .connecting, .changingBaud: return 0
        case .done: return 1
        default: return totalBytes == 0 ? 0 : min(1, Double(bytesWritten) / Double(totalBytes))
        }
    }
}

/// Flashes an ESP32 through its ROM serial bootloader, the way
/// `esptool --chip esp32 --no-stub write-flash` does, without esptool.
///
/// It talks to the ROM directly (no stub upload), which is slower than
/// esptool's default stub mode but needs no extra binary. Compressed transfer
/// (FLASH_DEFL_*) is available with `Options.compress`.
///
/// All calls block; run them on a background thread. Progress and log
/// callbacks are invoked on that thread.
public final class ESP32Flasher {
    public enum BeforeAction: Sendable {
        /// Pulse DTR/RTS to enter the bootloader (needs the auto-reset circuit).
        case resetIntoBootloader
        /// The chip is already in the bootloader (BOOT held while pressing EN).
        case noReset
    }

    public enum AfterAction: Sendable {
        /// Pulse EN so the new firmware starts.
        case hardReset
        /// Leave the chip in the bootloader.
        case stayInBootloader
    }

    public struct Options: Sendable {
        /// Rate to sync at. The ROM detects it; 115200 is what esptool uses.
        public var connectBaudRate = ESPROM.romBaudRate
        /// Rate to switch to for the transfer; nil stays at `connectBaudRate`.
        public var transferBaudRate: Int? = 921_600
        /// Slower rates to step down to, in order, when the board does not
        /// answer at `transferBaudRate` or the transfer fails there. After
        /// these comes `connectBaudRate`. Some USB bridges, drivers and
        /// cables cannot carry the fastest rates (seen on a CH340 under
        /// macOS: fine at 115200, silent at 921600).
        public var fallbackBaudRates = [460_800, 230_400]
        /// Send the image deflated (FLASH_DEFL_*), roughly halving transfer
        /// time. Off by default because esptool, too, only compresses by
        /// default with its stub: on the bare ROM path compression is opt-in
        /// (`--compress`) and less exercised.
        public var compress = false
        public var before = BeforeAction.resetIntoBootloader
        public var after = AfterAction.hardReset
        /// Flash chip size; the ESP32-2432S024 has 4 MB.
        public var flashSize = 4 * 1024 * 1024
        public var connectAttempts = 7
        public var blockAttempts = 3
        public var verify = true
        public var timeouts = Timeouts()
        /// Bytes that ask the firmware on the board for a full chip reset,
        /// sent at `downloadRequestBaudRate` while DTR holds GPIO0 low, so
        /// the ROM starts its loader (Glance firmware 0.1.1+: REBOOT mode 1).
        /// Tried once, before the DTR/RTS sequences. The way in on Windows,
        /// which cannot switch the two lines together (docs/serial.md,
        /// "Download mode from Windows"). Nil skips it.
        public var downloadRequest: [UInt8]?
        /// The rate the firmware listens at: its base rate after a reset.
        public var downloadRequestBaudRate = 921_600

        public init() {}
    }

    /// esptool 5 defaults. Tests shorten them.
    public struct Timeouts: Sendable {
        public var command: TimeInterval = 3
        public var sync: TimeInterval = 0.1
        /// How long the chip gets to answer the check after a rate switch.
        public var rateCheck: TimeInterval = 0.3
        public var eraseSecondsPerMB: TimeInterval = 40
        public var writeSecondsPerMB: TimeInterval = 40
        public var md5SecondsPerMB: TimeInterval = 8

        public init() {}

        func scaled(_ secondsPerMB: TimeInterval, bytes: Int) -> TimeInterval {
            max(command, secondsPerMB * Double(bytes) / 1_000_000)
        }
    }

    /// One image to write at a flash offset (e.g. bootloader at 0x1000,
    /// partition table at 0x8000, app at 0x10000, or a merged image at 0).
    public struct Region: Sendable {
        public var offset: UInt32
        public var data: Data
        public init(offset: UInt32, data: Data) {
            self.offset = offset
            self.data = data
        }
    }

    public var onProgress: ((FlashProgress) -> Void)?
    /// Human-readable steps, for a log pane.
    public var onLog: ((String) -> Void)?
    /// Every packet sent and received, for debugging.
    public var onTrace: ((String) -> Void)? {
        didSet { client.trace = onTrace }
    }

    public let options: Options
    private let link: ESPLink
    private let client: ESPROMClient
    private var connected = false
    private var askedFirmware = false
    /// Only transfer rates below this are tried; lowered each time one fails.
    private var rateCeiling = Int.max
    private var progress = FlashProgress(stage: .connecting, bytesWritten: 0, totalBytes: 0, region: 0, regionCount: 0)

    /// Uses an already-open link. The flasher takes over its `onReceive` and
    /// `onClose` until `finish()`.
    public init(link: ESPLink, options: Options = Options()) {
        self.link = link
        self.options = options
        self.client = ESPROMClient(link: link)
    }

    /// Opens `portPath`, flashes `regions`, closes the port. Blocks; run it
    /// off the main thread. The port must not be open elsewhere (the app
    /// should close its board connection first).
    @discardableResult
    public static func flash(portPath: String, regions: [Region], options: Options = Options(),
                             progress: ((FlashProgress) -> Void)? = nil, log: ((String) -> Void)? = nil) throws -> ChipInfo {
        let port: SerialPort
        do {
            port = try SerialPort(path: portPath, options: .init(baudRate: options.connectBaudRate))
        } catch {
            throw FlashError.serial("\(error)")
        }
        defer { port.close() }
        let flasher = ESP32Flasher(link: port, options: options)
        flasher.onProgress = progress
        flasher.onLog = log
        defer { flasher.finish() }
        return try flasher.flash(regions)
    }

    /// Stops the job at the next packet boundary; the blocked call throws
    /// `FlashError.cancelled`. The chip stays in the bootloader.
    public func cancel() { client.cancel() }

    /// Hands the link's callbacks back.
    public func finish() { client.detach() }

    /// Connects, writes every region, verifies and resets: the whole job.
    /// A transfer that fails at a fast rate is started again at the next
    /// slower one (when the board can be reset from here).
    ///
    /// When the job fails for good the chip is reset out of the bootloader
    /// (if `options.after` asks for a reset), so a board that had working
    /// firmware and was not written to runs it again instead of sitting dark.
    @discardableResult
    public func flash(_ regions: [Region]) throws -> ChipInfo {
        do {
            return try flashSteppingDown(regions)
        } catch {
            if options.after == .hardReset, (error as? FlashError) != .cancelled,
               (try? ResetSequence.runFirmware.run(on: link)) != nil {
                log("Reset the board out of the bootloader; it starts whatever is in its flash")
            }
            throw error
        }
    }

    private func flashSteppingDown(_ regions: [Region]) throws -> ChipInfo {
        var earlier: FlashError?
        while true {
            let chip: ChipInfo
            do {
                chip = try connect()
            } catch let error as FlashError {
                // The reason the job was restarted says more than "no answer".
                if case .noSync = error, let earlier { throw earlier }
                throw error
            }
            do {
                try write(regions)
                try resetAfter()
                return chip
            } catch let error as FlashError where canStepDown(after: error) {
                log("The transfer failed at \(link.baudRate) baud: \(error) Starting again at a lower speed.")
                earlier = error
                rateCeiling = link.baudRate
                connected = false
            }
        }
    }

    /// True when a failed transfer is worth repeating more slowly: the link
    /// runs above the connect rate and the chip can be put back in the
    /// bootloader.
    private func canStepDown(after error: FlashError) -> Bool {
        guard options.before == .resetIntoBootloader, link.baudRate > options.connectBaudRate else { return false }
        switch error {
        case .timeout, .badResponse, .rom, .md5Mismatch: return true
        default: return false
        }
    }

    /// The transfer rates still to try, fastest first.
    private var transferRates: [Int] {
        guard let first = options.transferBaudRate else { return [] }
        let slower = options.fallbackBaudRates.filter { $0 < first && $0 > options.connectBaudRate }
        return ([first] + slower).filter { $0 < rateCeiling && $0 != options.connectBaudRate }
    }

    // MARK: Connect

    /// Resets into the bootloader (per `options.before`), syncs, checks the
    /// chip is an ESP32, reads its MAC, switches baud rate and attaches flash.
    public func connect() throws -> ChipInfo {
        report(.connecting)
        try enterBootloader(afterFailedRate: nil)
        log("Connected to the ROM bootloader")

        let t = options.timeouts.command
        let magic = try client.readRegister(ESPROM.chipDetectMagicRegister, timeout: t)
        guard magic == ESPROM.esp32Magic else { throw FlashError.wrongChip(magic: magic) }

        func efuse(_ n: UInt32) throws -> UInt32 { try client.readRegister(ESPROM.efuseBase + 4 * n, timeout: t) }
        let word1 = try efuse(1), word2 = try efuse(2), word3 = try efuse(3), word5 = try efuse(5)
        let apbDate = try client.readRegister(ESPROM.apbCtlDate, timeout: t)
        // MAC: big-endian word2 then word1, skipping the 2-byte CRC (esptool ESP32ROM.read_mac).
        let macBytes = [UInt8](ESP32Chip.bigEndian(word2) + ESP32Chip.bigEndian(word1))
        let chip = ChipInfo(description: ESP32Chip.describe(word3: word3, word5: word5, apbCtlDate: apbDate),
                            mac: Array(macBytes[2..<8]))
        log("Chip: \(chip.description), MAC \(chip.macString)")

        for rate in transferRates {
            report(.changingBaud)
            if try switchRate(to: rate) { break }
            // The ROM is now at a rate this link cannot reach it at; only a
            // reset brings it back.
            rateCeiling = rate
            try enterBootloader(afterFailedRate: rate)
        }

        // The ESP32 ROM does not attach flash by itself. Pins come from eFuse
        // for chips with in-package flash; 0 means the default SPI pins.
        let pads = ESP32Chip.spiPadConfig(word3: word3, word5: word5)
        try client.check(ESPRequest(.spiAttach, data: ESPROM.words(pads, 0)), timeout: t)
        try client.check(ESPRequest(.spiSetParams, data: ESPROM.words(0, UInt32(options.flashSize), 64 * 1024, 4 * 1024, 256, 0xFFFF)), timeout: t)
        connected = true
        return chip
    }

    /// Puts the link at the connect rate, resets the chip into the bootloader
    /// (per `options.before`) and syncs. `afterFailedRate` is the transfer
    /// rate the chip just failed to answer at, for the error message.
    private func enterBootloader(afterFailedRate failedRate: Int?) throws {
        do { try link.setBaudRate(options.connectBaudRate) } catch { throw FlashError.serial("\(error)") }

        var lastHint: String?
        var synced = false
        var couldReset = options.before == .resetIntoBootloader
        if options.before == .resetIntoBootloader, failedRate == nil, !askedFirmware, let request = options.downloadRequest {
            askedFirmware = true
            synced = try askFirmwareForDownloadMode(request)
            if synced { log("The firmware restarted the chip into its loader") }
        }
        for attempt in 0..<options.connectAttempts where !synced {
            if options.before == .resetIntoBootloader {
                // esptool alternates a 50 ms and a 550 ms GPIO0 hold.
                let sequence = attempt % 2 == 0 ? ResetSequence.bootloader() : ResetSequence.bootloaderSlow
                do {
                    try sequence.run(on: link)
                } catch let error as SerialPortError where error.isModemControlUnsupported {
                    couldReset = false
                    if attempt == 0 && failedRate == nil {
                        log("This port cannot drive DTR/RTS, so the board was not reset. Hold BOOT and press EN to enter the bootloader.")
                    }
                } catch {
                    throw FlashError.serial("\(error)")
                }
                // Give the ROM time to print its boot message.
                Thread.sleep(forTimeInterval: 0.05)
            }
            let bootLog = client.noise
            if let hint = Self.bootModeHint(bootLog) { lastHint = hint }
            for _ in 0..<5 {
                client.flushInput()
                if try sync() { synced = true; break }
                Thread.sleep(forTimeInterval: 0.05)
            }
            if synced { break }
            // Without a reset the chip stays at the rate it cannot be reached at.
            if failedRate != nil && !couldReset { break }
            log("No answer yet (attempt \(attempt + 1) of \(options.connectAttempts))")
        }
        guard synced else {
            if let failedRate, !couldReset {
                throw FlashError.noSync(attempts: 1, hint: "The board went silent after the switch to \(failedRate) baud and this port cannot reset it. Put it in the bootloader again (hold BOOT, press EN) and flash at a lower speed.")
            }
            throw FlashError.noSync(attempts: options.connectAttempts, hint: lastHint)
        }
    }

    /// `Options.downloadRequest`: GPIO0 held low with DTR alone (EN stays
    /// high), the request at the firmware's rate, then a sync at the connect
    /// rate. True when the ROM answered; anything else leaves the line idle
    /// for the usual reset sequences.
    private func askFirmwareForDownloadMode(_ request: [UInt8]) throws -> Bool {
        do {
            try link.setModemLines(dtr: false, rts: false)
            try link.setBaudRate(options.downloadRequestBaudRate)
            link.discardInput()
            try link.setModemLines(dtr: true, rts: false)
            Thread.sleep(forTimeInterval: 0.05)
            link.write(Data(request))
            // The full reset, and the ROM sampling GPIO0 on the way up.
            Thread.sleep(forTimeInterval: 0.3)
            try link.setModemLines(dtr: false, rts: false)
            try link.setBaudRate(options.connectBaudRate)
        } catch let error as SerialPortError where error.isModemControlUnsupported {
            try? link.setBaudRate(options.connectBaudRate)
            return false
        } catch {
            throw FlashError.serial("\(error)")
        }
        for _ in 0..<5 {
            client.flushInput()
            if try sync() { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return false
    }

    /// Moves the ROM and the link to `rate`, then checks the chip answers
    /// there. False when it does not: the ROM is then out of reach until it
    /// is reset.
    private func switchRate(to rate: Int) throws -> Bool {
        let t = options.timeouts.command
        // The ESP32 ROM sets its UART divider from a crystal frequency it
        // estimated against the drifting internal 8 MHz clock, so the rate
        // asked for is scaled by the same error (esptool ESP32ROM.change_baud).
        let calibration = try client.readRegister(ESPROM.rtcCalibration, timeout: t)
        let word4 = try client.readRegister(ESPROM.efuseBase + 16, timeout: t)
        let romRate = ESP32Chip.romBaudRate(for: rate, calibration: calibration, efuseWord4: word4)
        if romRate == rate { log("Crystal calibration unreadable; asking for \(rate) baud unscaled") }
        // ROM form: new rate, then 0 (the stub wants the old rate there).
        _ = try client.command(ESPRequest(.changeBaudRate, data: ESPROM.words(UInt32(romRate), 0)), timeout: t)
        do { try link.setBaudRate(rate) } catch { throw FlashError.serial("\(error)") }
        // Let anything sent during the switch arrive, then drop it.
        Thread.sleep(forTimeInterval: 0.05)
        client.flushInput()

        // Both directions must work before megabytes depend on it: read a
        // register whose value is known.
        for _ in 0..<3 {
            do {
                if try client.readRegister(ESPROM.chipDetectMagicRegister, timeout: options.timeouts.rateCheck) == ESPROM.esp32Magic {
                    log("Switched to \(rate) baud")
                    return true
                }
            } catch let error as FlashError where error.isRetryable {
                // No answer, or a garbled one: try again on a clean line.
            }
            Thread.sleep(forTimeInterval: 0.02)
            client.flushInput()
        }
        let next = transferRates.first { $0 < rate } ?? options.connectBaudRate
        log("No answer at \(rate) baud (the chip was asked for \(romRate)); going back to the bootloader to use \(next)")
        return false
    }

    /// One SYNC exchange. The ROM answers a SYNC with eight responses; the
    /// first must come within the sync timeout, the rest are drained.
    private func sync() throws -> Bool {
        do {
            _ = try client.command(ESPRequest(.sync, data: ESPROM.syncPayload), timeout: options.timeouts.sync)
        } catch let error as FlashError where error.isRetryable {
            return false
        }
        for _ in 0..<7 {
            do { _ = try client.awaitResponse(to: nil, timeout: options.timeouts.sync) } catch let error as FlashError where error.isRetryable { break }
        }
        client.flushInput()
        return true
    }

    static func bootModeHint(_ bootLog: String) -> String? {
        guard let range = bootLog.range(of: "boot:0x") else { return nil }
        if bootLog.contains("waiting for download") {
            return "The chip is in download mode but does not answer: check the serial wiring (TX path)."
        }
        let mode = bootLog[range.upperBound...].prefix { $0.isHexDigit }
        return "The chip booted in the wrong mode (boot:0x\(mode)); it needs GPIO0 low at reset. Hold BOOT and press EN."
    }

    // MARK: Write

    /// Writes and verifies each region. `connect()` must have succeeded.
    public func write(_ regions: [Region]) throws {
        guard connected else { throw FlashError.badResponse(command: "write", detail: "not connected") }
        let prepared = try prepare(regions)
        progress.totalBytes = prepared.reduce(0) { $0 + $1.data.count }
        progress.regionCount = prepared.count
        progress.bytesWritten = 0

        for (index, region) in prepared.enumerated() {
            progress.region = index
            try writeRegion(region)
            if options.verify { try verify(region) }
        }
    }

    /// Pads to 4 bytes (as esptool does) and checks bounds and alignment.
    private func prepare(_ regions: [Region]) throws -> [Region] {
        guard !regions.isEmpty else { throw FlashError.invalidImage("nothing to write") }
        let sorted = regions.sorted { $0.offset < $1.offset }
        var previousEnd: UInt64 = 0
        var out: [Region] = []
        for region in sorted {
            guard !region.data.isEmpty else { throw FlashError.invalidImage(String(format: "empty image at 0x%x", region.offset)) }
            guard region.offset % UInt32(ESPROM.flashSectorSize) == 0 else {
                throw FlashError.invalidImage(String(format: "offset 0x%x is not on a 4 KB sector boundary", region.offset))
            }
            var data = region.data
            if data.count % 4 != 0 { data.append(contentsOf: [UInt8](repeating: 0xFF, count: 4 - data.count % 4)) }
            let end = UInt64(region.offset) + UInt64(data.count)
            guard UInt64(region.offset) >= previousEnd else {
                throw FlashError.invalidImage(String(format: "images overlap at 0x%x", region.offset))
            }
            guard end <= UInt64(options.flashSize) else {
                throw FlashError.invalidImage(String(format: "image at 0x%x runs past the end of the %d MB flash", region.offset, options.flashSize >> 20))
            }
            previousEnd = end
            out.append(Region(offset: region.offset, data: data))
        }
        return out
    }

    private func writeRegion(_ region: Region) throws {
        let blockSize = ESPROM.flashBlockSize
        let size = region.data.count
        let t = options.timeouts
        let startWritten = progress.bytesWritten

        var compressed: Deflate.Output?
        if options.compress {
            let output = Deflate.zlib(region.data)
            if output.data.count < size { compressed = output } else { log("Image does not compress; sending it as is") }
        }

        report(.erasing)
        let begin = Date()
        if let compressed {
            let blocks = (compressed.data.count + blockSize - 1) / blockSize
            // The ROM wants the uncompressed size rounded up to whole packets
            // and erases that much before answering.
            let eraseSize = (size + blockSize - 1) / blockSize * blockSize
            log(String(format: "Erasing and writing %d bytes at 0x%08x (%d compressed)", size, region.offset, compressed.data.count))
            try client.check(ESPRequest(.flashDeflBegin, data: ESPROM.words(UInt32(eraseSize), UInt32(blocks), UInt32(blockSize), region.offset)),
                             timeout: t.scaled(t.eraseSecondsPerMB, bytes: eraseSize))
            report(.writing)
            var previous = 0
            for seq in 0..<blocks {
                let start = seq * blockSize
                let block = compressed.data.subdata(in: start..<min(start + blockSize, compressed.data.count))
                let produced = compressed.uncompressedCount(afterCompressedBytes: start + block.count)
                try sendBlock(.flashDeflData, block, sequence: seq,
                              timeout: t.scaled(t.writeSecondsPerMB, bytes: produced - previous))
                previous = produced
                progress.bytesWritten = startWritten + min(produced, size)
                report(.writing)
            }
        } else {
            let blocks = (size + blockSize - 1) / blockSize
            log(String(format: "Erasing and writing %d bytes at 0x%08x", size, region.offset))
            try client.check(ESPRequest(.flashBegin, data: ESPROM.words(UInt32(size), UInt32(blocks), UInt32(blockSize), region.offset)),
                             timeout: t.scaled(t.eraseSecondsPerMB, bytes: size))
            report(.writing)
            for seq in 0..<blocks {
                let start = seq * blockSize
                var block = region.data.subdata(in: start..<min(start + blockSize, size))
                let real = block.count
                // The ROM only takes whole packets; pad the last with erased-flash bytes.
                if block.count < blockSize { block.append(contentsOf: [UInt8](repeating: 0xFF, count: blockSize - block.count)) }
                try sendBlock(.flashData, block, sequence: seq, timeout: t.command)
                progress.bytesWritten = startWritten + start + real
                report(.writing)
            }
        }
        progress.bytesWritten = startWritten + size
        log(String(format: "Wrote %d bytes in %.1f s", size, Date().timeIntervalSince(begin)))
        // No FLASH_END / FLASH_DEFL_END: on the ROM loader that leaves the
        // bootloader, and esptool skips it too. Data is in flash once the last
        // block is acknowledged.
    }

    private func sendBlock(_ command: ESPCommand, _ block: Data, sequence: Int, timeout: TimeInterval) throws {
        let request = ESPRequest(command, data: ESPROM.dataPayload(block, sequence: UInt32(sequence)), checksum: ESPROM.checksum(block))
        var attempt = 1
        while true {
            do {
                try client.check(request, timeout: timeout)
                return
            } catch let error as FlashError where error.isRetryable && attempt < options.blockAttempts {
                log("Block \(sequence) failed (\(error)); retrying")
                attempt += 1
                // Drop any half-received reply before resending.
                Thread.sleep(forTimeInterval: 0.01)
                client.flushInput()
            }
        }
    }

    private func verify(_ region: Region) throws {
        report(.verifying)
        let t = options.timeouts
        let expected = MD5.hex(region.data)
        // The ROM answers with the digest as 32 hex characters.
        let (_, digest) = try client.check(ESPRequest(.spiFlashMD5, data: ESPROM.words(region.offset, UInt32(region.data.count), 0, 0)),
                                           responseDataLength: 32, timeout: t.scaled(t.md5SecondsPerMB, bytes: region.data.count))
        let actual = String(decoding: digest, as: UTF8.self).lowercased()
        guard actual == expected else { throw FlashError.md5Mismatch(offset: region.offset, expected: expected, actual: actual) }
        log(String(format: "Verified 0x%08x (MD5 %@)", region.offset, expected))
    }

    // MARK: After

    /// Applies `options.after`.
    public func resetAfter() throws {
        if options.after == .hardReset {
            report(.resetting)
            do {
                try ResetSequence.runFirmware.run(on: link)
                log("Reset the board into the new firmware")
            } catch let error as SerialPortError where error.isModemControlUnsupported {
                log("This port cannot drive RTS; press EN to start the new firmware.")
            } catch {
                throw FlashError.serial("\(error)")
            }
        }
        report(.done)
    }

    // MARK: Helpers

    private func report(_ stage: FlashProgress.Stage) {
        progress.stage = stage
        onProgress?(progress)
    }

    private func log(_ message: String) { onLog?(message) }
}

/// ESP32 eFuse decoding, from esptool's `ESP32ROM`.
enum ESP32Chip {
    static func bigEndian(_ word: UInt32) -> [UInt8] {
        [UInt8(word >> 24), UInt8((word >> 16) & 0xFF), UInt8((word >> 8) & 0xFF), UInt8(word & 0xFF)]
    }

    static func describe(word3: UInt32, word5: UInt32, apbCtlDate: UInt32) -> String {
        let pkg = Int((word3 >> 9) & 0x07) + Int((word3 >> 2) & 0x1) << 3
        let bits = (apbCtlDate >> 31 & 1) << 2 | (word5 >> 20 & 1) << 1 | (word3 >> 15 & 1)
        let major: Int = [0: 0, 1: 1, 3: 2, 7: 3][bits] ?? 0
        let minor = Int((word5 >> 24) & 0x3)
        let rev3 = major == 3
        let singleCore = word3 & 1 != 0
        let name: String
        switch pkg {
        case 0: name = singleCore ? "ESP32-S0WDQ6" : rev3 ? "ESP32-D0WDQ6-V3" : "ESP32-D0WDQ6"
        case 1: name = singleCore ? "ESP32-S0WD" : rev3 ? "ESP32-D0WD-V3" : "ESP32-D0WD"
        case 2: name = "ESP32-D2WD"
        case 4: name = "ESP32-U4WDH"
        case 5: name = rev3 ? "ESP32-PICO-V3" : "ESP32-PICO-D4"
        case 6: name = "ESP32-PICO-V3-02"
        case 7: name = "ESP32-D0WDR2-V3"
        default: name = "Unknown ESP32"
        }
        return "\(name) (revision v\(major).\(minor))"
    }

    /// The value to put in CHANGE_BAUDRATE so the ESP32 ROM ends up at `rate`.
    /// The ROM believes the crystal runs at `cali * 15625 * ck8m / 40` Hz
    /// (RTC calibration register, eFuse CK8M_FREQ) and divides by that; the
    /// real crystal is 40 or 26 MHz. Returns `rate` itself when the inputs
    /// give nothing plausible.
    static func romBaudRate(for rate: Int, calibration: UInt32, efuseWord4: UInt32) -> Int {
        let caliValue = Double((calibration >> 7) & 0x01FF_FFFF)
        let ck8m = Double(efuseWord4 & 0xFF)
        let romFrequency = caliValue * 15625 * ck8m / 40
        let crystal: Double = romFrequency > 33_000_000 ? 40_000_000 : 26_000_000
        let scaled = Int((Double(rate) * romFrequency / crystal).rounded(.down))
        // A real chip is off by a few percent at most.
        guard scaled > rate / 2, scaled < rate * 2 else { return rate }
        return scaled
    }

    /// SPI_ATTACH argument from the eFuse flash pad configuration; 0 when
    /// the default pins are used (always on an ESP32-WROOM-32).
    static func spiPadConfig(word3: UInt32, word5: UInt32) -> UInt32 {
        let clk = word5 & 0x1F, q = (word5 >> 5) & 0x1F, d = (word5 >> 10) & 0x1F, cs = (word5 >> 15) & 0x1F
        let hd = (word3 >> 4) & 0x1F
        return hd << 24 | cs << 18 | d << 12 | q << 6 | clk
    }
}
