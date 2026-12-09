import Foundation
@testable import GlanceSerial

#if !os(Windows)
/// A stand-in for the ESP32 ROM serial bootloader on the master side of a
/// pseudo-terminal. It follows Espressif's serial protocol page and esptool's
/// expectations as read for this project, and is deliberately stricter than a
/// real chip: anything off-spec is recorded in `violations`, which tests
/// expect to stay empty.
///
/// Flash is modelled as NOR: erase sets bytes to 0xFF, programming can only
/// clear bits, so a write to unerased flash shows up as corruption.
final class SimulatedROM {
    enum Fault {
        /// Remove one byte from the Nth (0-based) FLASH_DATA/FLASH_DEFL_DATA
        /// packet as it arrives, as if the line lost it. `reply` chooses
        /// whether the ROM answers with "invalid message" or stays silent.
        case dropByteInDataPacket(index: Int, reply: Bool)
        /// Flip one data byte in the Nth data packet so its checksum fails.
        case corruptDataPacket(index: Int)
        /// Stop answering anything once this many data packets have arrived.
        case goSilentAfterDataPackets(Int)
        /// Answer the MD5 request with the digest of different data.
        case wrongMD5
        /// Ignore SYNC this many times before answering.
        case ignoreSyncs(Int)
        /// Hear nothing while the UART runs faster than this, like a chip
        /// behind a USB bridge that cannot do the rate. Only `reset()` (the
        /// EN pin) brings it back.
        case deafAbove(Int)
        /// Lose every data packet while the UART runs faster than this: a
        /// link that carries short commands but not a long transfer.
        case dataLostAbove(Int)
    }

    struct Registers {
        // An ESP32-D0WD-V3 rev 3.1 with MAC 24:0a:c4:12:34:56 (words chosen
        // so esptool's decoding gives those values).
        static let defaults: [UInt32: UInt32] = [
            ESPROM.chipDetectMagicRegister: ESPROM.esp32Magic,
            ESPROM.efuseBase + 4: 0xC412_3456,     // MAC low word
            ESPROM.efuseBase + 8: 0x0000_240A,     // CRC byte(s) + MAC high bytes
            ESPROM.efuseBase + 12: 0x0000_A200,    // pkg 1 (D0WD), rev bit 0
            ESPROM.efuseBase + 20: 0x0110_0000,    // rev bit 1, minor 1
            ESPROM.apbCtlDate: 0x8000_0000,        // rev bit 2
            0x3FF4_0014: 347,                      // UART_CLKDIV: 40 MHz crystal at 115200 baud
            ESPROM.efuseBase + 16: 0x0000_0080,    // CK8M_FREQ = 128
            ESPROM.rtcCalibration: 790 << 7,       // the ROM thinks the crystal is 39.5 MHz
            spiW0: 0x0016_40EF,                    // JEDEC id of a 4 MB Winbond W25Q32
        ]
        // esptool reads the flash id by driving the SPI peripheral: it sets
        // SPI_CMD, polls until the hardware clears it, then reads W0.
        static let spiCmd: UInt32 = 0x3FF4_2000
        static let spiW0: UInt32 = 0x3FF4_2080
    }

    let pty: PseudoTerminal
    var faults: [Fault] = []
    /// Delay before each response, to look like a real erase/write.
    var responseDelay: TimeInterval = 0

    private let lock = NSLock()
    private var _violations: [String] = []
    private var _requests: [ESPRequest] = []
    private var _rawFrames: [Data] = []
    private(set) var flash = [UInt8](repeating: 0xFF, count: 4 * 1024 * 1024)
    private var registers = Registers.defaults
    private var synced = false
    private var attached = false
    private var syncsIgnored = 0
    private var dataPackets = 0
    private var silent = false
    private var baud = 115_200
    private var stopRequested = false
    private var resetRequested = false
    private var resets = 0
    private var thread: Thread?

    private struct Download {
        var compressed: Bool
        var offset: Int
        var size: Int
        var blocks: Int
        var blockSize: Int
        var nextSeq = 0
        var stream: [UInt8] = []
    }
    private var download: Download?

    var violations: [String] { lock.withLock { _violations } }
    var requests: [ESPRequest] { lock.withLock { _requests } }
    /// Every SLIP frame as it came off the wire, delimiters included.
    var rawFrames: [Data] { lock.withLock { _rawFrames } }
    var currentBaud: Int { lock.withLock { baud } }

    init(pty: PseudoTerminal) {
        self.pty = pty
    }

    func start() {
        let t = Thread { [self] in run() }
        t.name = "SimulatedROM"
        thread = t
        t.start()
    }

    func stop() {
        lock.withLock { stopRequested = true }
    }

    /// The EN pin: back to 115200 baud, unsynced, flash detached. Flash
    /// contents stay. Takes effect before the next packet is handled.
    func reset() {
        lock.withLock { resetRequested = true; resets += 1 }
    }

    /// How many times `reset()` was called.
    var resetCount: Int { lock.withLock { resets } }

    func flashContents(at offset: Int, count: Int) -> [UInt8] {
        lock.withLock { Array(flash[offset..<offset + count]) }
    }

    private func violation(_ text: String) {
        lock.withLock { _violations.append(text) }
    }

    // MARK: Wire

    private func run() {
        var frame = [UInt8]()
        var inFrame = false
        while !lock.withLock({ stopRequested }) {
            guard let chunk = pty.read(timeout: 0.05) else { return }
            for byte in chunk {
                if byte == SLIP.end {
                    if inFrame && !frame.isEmpty {
                        lock.withLock { _rawFrames.append(Data([SLIP.end] + frame + [SLIP.end])) }
                        handleFrame(frame)
                        frame.removeAll()
                        inFrame = false
                    } else {
                        inFrame = true
                    }
                } else if inFrame {
                    frame.append(byte)
                } else {
                    violation(String(format: "byte 0x%02x outside a SLIP frame", byte))
                }
            }
        }
    }

    private func handleFrame(_ escaped: [UInt8]) {
        var packet = [UInt8]()
        var escape = false
        for byte in escaped {
            if escape {
                escape = false
                switch byte {
                case SLIP.escapedEnd: packet.append(SLIP.end)
                case SLIP.escapedEscape: packet.append(SLIP.escape)
                default:
                    violation("bad SLIP escape")
                    return
                }
            } else if byte == SLIP.escape {
                escape = true
            } else {
                packet.append(byte)
            }
        }
        if escape { violation("frame ends inside an escape") }
        handlePacket(packet)
    }

    private func reply(_ opcode: UInt8, value: UInt32 = 0, data: [UInt8] = [], status: UInt8 = 0, error: UInt8 = 0) {
        guard !silent else { return }
        if responseDelay > 0 { Thread.sleep(forTimeInterval: responseDelay) }
        let response = ESPResponse(opcode: opcode, value: value, data: Data(data + [status, error, 0, 0]))
        pty.write(SLIP.encode(response.encoded()))
    }

    // MARK: Protocol

    private func handlePacket(_ original: [UInt8]) {
        if lock.withLock({ let r = resetRequested; resetRequested = false; return r }) {
            lock.withLock { baud = 115_200 }
            synced = false
            attached = false
            silent = false
            download = nil
        }
        let rate = lock.withLock { baud }
        for case let .deafAbove(limit) in faults where rate > limit { return }
        var packet = original
        let isData = packet.count > 1 && (packet[1] == ESPCommand.flashData.rawValue || packet[1] == ESPCommand.flashDeflData.rawValue)
        if isData {
            for case let .dataLostAbove(limit) in faults where rate > limit { return }
            let index = dataPackets
            dataPackets += 1
            for fault in faults {
                switch fault {
                case let .dropByteInDataPacket(i, reply) where i == index:
                    packet.remove(at: 8 + 16 + 100)
                    if !reply { return }
                case let .corruptDataPacket(i) where i == index:
                    packet[8 + 16 + 5] ^= 0x40
                case let .goSilentAfterDataPackets(n) where index >= n:
                    silent = true
                default: break
                }
            }
        }
        if silent { return }

        guard packet.count >= 8, packet[0] == 0 else {
            violation("not a request packet: \(packet.prefix(8).map { String(format: "%02x", $0) })")
            return
        }
        guard let request = ESPRequest.decode(Data(packet)) else {
            // Size field does not match: what a lost byte looks like.
            reply(packet[1], status: 1, error: 0x05)
            return
        }
        lock.withLock { _requests.append(request) }
        let data = [UInt8](request.data)

        guard let command = request.command else {
            violation("unknown opcode \(request.opcode)")
            reply(request.opcode, status: 1, error: 0x05)
            return
        }
        if command != .sync && !synced {
            violation("\(command.name) before SYNC")
            return
        }
        if ![.flashData, .flashDeflData, .memData].contains(command) && request.checksum != 0 {
            violation("\(command.name) carries a checksum")
        }

        func expectLength(_ n: Int) -> Bool {
            if data.count != n { violation("\(command.name) has \(data.count) data bytes, expected \(n)"); return false }
            return true
        }
        func word(_ i: Int) -> Int { Int(data.readLE32(i * 4)) }

        switch command {
        case .sync:
            guard Data(data) == ESPROM.syncPayload else { violation("SYNC payload differs"); return }
            var ignore = 0
            for case let .ignoreSyncs(n) in faults { ignore = n }
            if syncsIgnored < ignore { syncsIgnored += 1; return }
            synced = true
            // The ROM answers a SYNC eight times.
            for _ in 0..<8 { reply(command.rawValue, value: 0x2012_0707) }

        case .readReg:
            guard expectLength(4) else { return }
            reply(command.rawValue, value: registers[UInt32(word(0))] ?? 0)

        case .writeReg:
            guard expectLength(16) else { return }
            let address = UInt32(word(0))
            // SPI commands complete at once; W0 keeps the flash id.
            if address != Registers.spiCmd && address != Registers.spiW0 { registers[address] = UInt32(word(1)) }
            reply(command.rawValue)

        case .spiAttach:
            // The ROM form is 8 bytes (pins, legacy flag); the stub's is 4.
            guard expectLength(8) else { return }
            attached = true
            reply(command.rawValue)

        case .spiSetParams:
            guard expectLength(24) else { return }
            if word(1) != flash.count { violation("SPI_SET_PARAMS size \(word(1)) for a \(flash.count)-byte flash") }
            if word(2) != 0x10000 || word(3) != 0x1000 || word(4) != 0x100 || word(5) != 0xFFFF {
                violation("SPI_SET_PARAMS geometry differs from esptool's")
            }
            reply(command.rawValue)

        case .changeBaudRate:
            guard expectLength(8) else { return }
            if word(1) != 0 { violation("CHANGE_BAUDRATE second word must be 0 for the ROM") }
            reply(command.rawValue)
            // What the UART really ends up at: the ROM divides its believed
            // crystal frequency, the real crystal is 40 MHz.
            let cali = Double((registers[ESPROM.rtcCalibration] ?? 0) >> 7 & 0x01FF_FFFF)
            let believed = cali * 15625 * Double((registers[ESPROM.efuseBase + 16] ?? 0) & 0xFF) / 40
            let effective = believed > 0 ? Int((Double(word(0)) * 40_000_000 / believed).rounded()) : word(0)
            lock.withLock { baud = effective }

        case .flashBegin, .flashDeflBegin:
            // The ESP32 ROM takes exactly four words (no encryption flag).
            guard expectLength(16) else { return }
            guard attached else { violation("\(command.name) before SPI_ATTACH"); return }
            if let d = download, d.nextSeq < d.blocks { violation("\(command.name) while a download is unfinished") }
            let (size, blocks, blockSize, offset) = (word(0), word(1), word(2), word(3))
            if blockSize != ESPROM.flashBlockSize { violation("block size \(blockSize)") }
            if offset % ESPROM.flashSectorSize != 0 { violation(String(format: "offset 0x%x not sector aligned", offset)) }
            if command == .flashDeflBegin && size % blockSize != 0 { violation("FLASH_DEFL_BEGIN size \(size) not rounded to the block size") }
            if command == .flashBegin && blocks != (size + blockSize - 1) / blockSize { violation("FLASH_BEGIN block count \(blocks) for \(size) bytes") }
            guard offset + size <= flash.count else { reply(command.rawValue, status: 1, error: 0x06); return }
            // Erase whole sectors covering the region.
            let start = offset / ESPROM.flashSectorSize * ESPROM.flashSectorSize
            let end = (offset + size + ESPROM.flashSectorSize - 1) / ESPROM.flashSectorSize * ESPROM.flashSectorSize
            lock.withLock { for i in start..<min(end, flash.count) { flash[i] = 0xFF } }
            download = Download(compressed: command == .flashDeflBegin, offset: offset, size: size, blocks: blocks, blockSize: blockSize)
            reply(command.rawValue)

        case .flashData, .flashDeflData:
            guard var d = download else { violation("\(command.name) without BEGIN"); reply(command.rawValue, status: 1, error: 0x06); return }
            guard (command == .flashDeflData) == d.compressed else { violation("\(command.name) does not match the BEGIN"); return }
            guard data.count >= 16 else { violation("\(command.name) shorter than its header"); return }
            let (length, seq) = (word(0), word(1))
            let block = Array(data[16...])
            if word(2) != 0 || word(3) != 0 { violation("\(command.name) header padding not zero") }
            guard length == block.count else { reply(command.rawValue, status: 1, error: 0x05); return }
            guard UInt32(ESPROM.checksum(Data(block))) == request.checksum else { reply(command.rawValue, status: 1, error: 0x07); return }
            guard seq == d.nextSeq, seq < d.blocks else {
                violation("\(command.name) seq \(seq), expected \(d.nextSeq) of \(d.blocks)")
                reply(command.rawValue, status: 1, error: 0x06)
                return
            }
            if d.compressed {
                if block.count > d.blockSize { violation("compressed block of \(block.count) bytes") }
                d.stream += block
            } else {
                if block.count != d.blockSize { violation("uncompressed block of \(block.count) bytes, must be padded to \(d.blockSize)") }
                program(at: d.offset + seq * d.blockSize, block)
            }
            d.nextSeq += 1
            download = d
            if d.compressed && d.nextSeq == d.blocks {
                // The real ROM inflates as it goes; inflating at the end checks
                // the same stream.
                do {
                    let out = try Inflate.zlib(Data(d.stream))
                    if out.count > d.size { violation("inflated \(out.count) bytes, more than the \(d.size) announced") }
                    program(at: d.offset, out)
                } catch {
                    violation("compressed stream does not inflate: \(error)")
                    reply(command.rawValue, status: 1, error: 0x0B)
                    return
                }
            }
            reply(command.rawValue)

        case .flashEnd, .flashDeflEnd:
            guard expectLength(4) else { return }
            violation("\(command.name) sent: on the ROM this leaves the bootloader")
            reply(command.rawValue)

        case .spiFlashMD5:
            guard expectLength(16) else { return }
            if let d = download, d.nextSeq < d.blocks { violation("SPI_FLASH_MD5 during an unfinished download") }
            let (offset, size) = (word(0), word(1))
            guard offset + size <= flash.count else { reply(command.rawValue, status: 1, error: 0x0A); return }
            var md5 = MD5()
            md5.update(lock.withLock { Array(flash[offset..<offset + size]) })
            var digest = md5.finalize()
            if faults.contains(where: { if case .wrongMD5 = $0 { return true }; return false }) { digest[0] ^= 1 }
            reply(command.rawValue, data: Array(digest.map { String(format: "%02x", $0) }.joined().utf8))

        default:
            // Commands the ESP32 ROM does not have (GET_SECURITY_INFO) or this
            // simulator does not model.
            reply(command.rawValue, status: 1, error: 0x05)
        }
    }

    /// NOR programming: bits can only go from 1 to 0.
    private func program(at offset: Int, _ bytes: [UInt8]) {
        lock.withLock {
            for (i, b) in bytes.enumerated() where offset + i < flash.count {
                if flash[offset + i] != 0xFF && b != 0xFF { _violations.append(String(format: "write to unerased flash at 0x%x", offset + i)) }
                flash[offset + i] &= b
            }
        }
    }
}
#endif
