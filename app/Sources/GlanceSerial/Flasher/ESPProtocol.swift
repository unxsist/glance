import Foundation

/// Command opcodes of the ESP32 ROM serial bootloader. Values from
/// Espressif's "Serial Protocol" page and esptool 5's `ESPLoader.ESP_CMDS`.
public enum ESPCommand: UInt8, CaseIterable, Sendable {
    case flashBegin = 0x02
    case flashData = 0x03
    case flashEnd = 0x04
    case memBegin = 0x05
    case memEnd = 0x06
    case memData = 0x07
    case sync = 0x08
    case writeReg = 0x09
    case readReg = 0x0A
    case spiSetParams = 0x0B
    case spiAttach = 0x0D
    case readFlashSlow = 0x0E
    case changeBaudRate = 0x0F
    case flashDeflBegin = 0x10
    case flashDeflData = 0x11
    case flashDeflEnd = 0x12
    case spiFlashMD5 = 0x13
    case getSecurityInfo = 0x14

    public var name: String {
        switch self {
        case .flashBegin: return "FLASH_BEGIN"
        case .flashData: return "FLASH_DATA"
        case .flashEnd: return "FLASH_END"
        case .memBegin: return "MEM_BEGIN"
        case .memEnd: return "MEM_END"
        case .memData: return "MEM_DATA"
        case .sync: return "SYNC"
        case .writeReg: return "WRITE_REG"
        case .readReg: return "READ_REG"
        case .spiSetParams: return "SPI_SET_PARAMS"
        case .spiAttach: return "SPI_ATTACH"
        case .readFlashSlow: return "READ_FLASH_SLOW"
        case .changeBaudRate: return "CHANGE_BAUDRATE"
        case .flashDeflBegin: return "FLASH_DEFL_BEGIN"
        case .flashDeflData: return "FLASH_DEFL_DATA"
        case .flashDeflEnd: return "FLASH_DEFL_END"
        case .spiFlashMD5: return "SPI_FLASH_MD5"
        case .getSecurityInfo: return "GET_SECURITY_INFO"
        }
    }

    static func name(of opcode: UInt8) -> String {
        ESPCommand(rawValue: opcode)?.name ?? String(format: "command 0x%02x", opcode)
    }
}

/// A request packet (before SLIP framing):
/// `00 | op | size:u16le | checksum:u32le | data[size]`.
public struct ESPRequest: Equatable, Sendable {
    public var opcode: UInt8
    public var data: Data
    public var checksum: UInt32

    public init(_ command: ESPCommand, data: Data = Data(), checksum: UInt32 = 0) {
        self.init(opcode: command.rawValue, data: data, checksum: checksum)
    }

    public init(opcode: UInt8, data: Data, checksum: UInt32 = 0) {
        self.opcode = opcode
        self.data = data
        self.checksum = checksum
    }

    public var command: ESPCommand? { ESPCommand(rawValue: opcode) }

    public func encoded() -> Data {
        var out = Data([0x00, opcode])
        out.appendLE(UInt16(data.count))
        out.appendLE(checksum)
        out.append(data)
        return out
    }

    /// Parses a request, checking the direction byte and that the size field
    /// matches the data that arrived. Used by the simulated bootloader.
    public static func decode(_ packet: Data) -> ESPRequest? {
        let bytes = [UInt8](packet)
        guard bytes.count >= 8, bytes[0] == 0x00 else { return nil }
        let size = Int(bytes.readLE16(2))
        guard size == bytes.count - 8 else { return nil }
        return ESPRequest(opcode: bytes[1], data: Data(bytes[8...]), checksum: bytes.readLE32(4))
    }
}

/// A response packet: `01 | op | size:u16le | value:u32le | data[size]`.
/// The ESP32 ROM ends `data` with four status bytes (status, error, 0, 0).
public struct ESPResponse: Equatable, Sendable {
    public var opcode: UInt8
    public var value: UInt32
    public var data: Data

    public init(opcode: UInt8, value: UInt32 = 0, data: Data) {
        self.opcode = opcode
        self.value = value
        self.data = data
    }

    public func encoded() -> Data {
        var out = Data([0x01, opcode])
        out.appendLE(UInt16(data.count))
        out.appendLE(value)
        out.append(data)
        return out
    }

    /// Parses a response; nil for anything that is not one.
    public static func decode(_ packet: Data) -> ESPResponse? {
        let bytes = [UInt8](packet)
        guard bytes.count >= 8, bytes[0] == 0x01 else { return nil }
        // The size field is not checked, as in esptool, which has years of use
        // on real chips behind it; the status bytes are found by position.
        return ESPResponse(opcode: bytes[1], value: bytes.readLE32(4), data: Data(bytes[8...]))
    }
}

/// Protocol constants and payload builders for the ESP32 ROM loader.
public enum ESPROM {
    /// Seed of the data checksum.
    public static let checksumSeed: UInt8 = 0xEF
    /// Packet size the ROM is sent flash data in (esptool's ROM FLASH_WRITE_SIZE).
    public static let flashBlockSize = 0x400
    public static let flashSectorSize = 0x1000
    /// Rate the ROM starts at (it auto-detects from the SYNC pulse train,
    /// but esptool always opens at this rate).
    public static let romBaudRate = 115_200
    /// Number of status bytes the ESP32 ROM appends to every response.
    public static let statusLength = 4

    /// Register holding a chip-specific magic value; 0x00F01D83 on the ESP32.
    public static let chipDetectMagicRegister: UInt32 = 0x4000_1000
    public static let esp32Magic: UInt32 = 0x00F0_1D83
    /// ESP32 eFuse read registers (EFUSE_BLK0_RDATAn = base + 4n).
    public static let efuseBase: UInt32 = 0x3FF5_A000
    public static let apbCtlDate: UInt32 = 0x3FF6_607C
    /// RTC_CNTL calibration result the ROM uses to estimate the crystal.
    public static let rtcCalibration: UInt32 = 0x3FF5_F06C

    /// XOR of all bytes, starting from 0xEF. Only FLASH_DATA, FLASH_DEFL_DATA
    /// and MEM_DATA carry it.
    public static func checksum(_ data: Data) -> UInt32 {
        var state = checksumSeed
        for byte in data { state ^= byte }
        return UInt32(state)
    }

    /// SYNC payload: 07 07 12 20 then 32 x 55, which gives the ROM's baud
    /// detector a clean square wave.
    public static let syncPayload = Data([0x07, 0x07, 0x12, 0x20] + [UInt8](repeating: 0x55, count: 32))

    /// The payload of FLASH_DATA / FLASH_DEFL_DATA / MEM_DATA:
    /// `size, seq, 0, 0` then the data.
    public static func dataPayload(_ block: Data, sequence: UInt32) -> Data {
        words(UInt32(block.count), sequence, 0, 0) + block
    }

    public static func words(_ values: UInt32...) -> Data {
        var out = Data()
        for v in values { out.appendLE(v) }
        return out
    }
}

/// A failure the ROM reported in a response's status bytes. Codes from
/// Espressif's serial protocol documentation.
public struct ESPROMError: Error, Equatable, CustomStringConvertible, Sendable {
    public var command: String
    public var status: UInt8
    public var code: UInt8

    public var reason: String {
        switch code {
        case 0x05: return "received message is invalid"
        case 0x06: return "failed to act on received message"
        case 0x07: return "invalid CRC in message"
        case 0x08: return "flash write error"
        case 0x09: return "flash read error"
        case 0x0A: return "flash read length error"
        case 0x0B: return "deflate error"
        case 0x0C: return "deflate Adler-32 error"
        case 0x0D: return "deflate parameter error"
        default: return String(format: "error 0x%02x", code)
        }
    }

    public var description: String { "\(command) failed: \(reason)" }
}

extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) { append(UInt8((value >> UInt32(shift)) & 0xFF)) }
    }
}

extension Array where Element == UInt8 {
    func readLE16(_ offset: Int) -> UInt16 { UInt16(self[offset]) | UInt16(self[offset + 1]) << 8 }
    func readLE32(_ offset: Int) -> UInt32 {
        UInt32(self[offset]) | UInt32(self[offset + 1]) << 8 | UInt32(self[offset + 2]) << 16 | UInt32(self[offset + 3]) << 24
    }
}

extension Data {
    /// Little-endian u32 at `offset` from the start of this data.
    public func le32(at offset: Int) -> UInt32 {
        [UInt8](self[(startIndex + offset)..<(startIndex + offset + 4)]).readLE32(0)
    }
}
