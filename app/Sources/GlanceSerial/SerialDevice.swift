import Foundation

/// USB descriptor details of the device behind a serial port.
public struct USBIdentity: Equatable, Hashable, Sendable {
    public var vendorID: UInt16
    public var productID: UInt16
    public var serialNumber: String?
    public var manufacturer: String?
    public var product: String?
    /// Where it is plugged in: the IOKit `locationID` as hex on macOS
    /// (e.g. `0x01120000`), the sysfs bus path on Linux (e.g. `1-2.3`).
    /// Stable for one physical socket, so it tells apart two boards that
    /// share a serial number (CH340s have none).
    public var location: String?

    public init(vendorID: UInt16, productID: UInt16, serialNumber: String? = nil,
                manufacturer: String? = nil, product: String? = nil, location: String? = nil) {
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.manufacturer = manufacturer
        self.product = product
        self.location = location
    }

    /// `1a86:7523`.
    public var vidPid: String { String(format: "%04x:%04x", vendorID, productID) }
}

/// The USB-serial bridge chip family, from the USB vendor and product id.
public enum SerialBridge: String, Equatable, Hashable, Sendable, CaseIterable {
    /// WCH CH340/CH341: the ESP32-2432S024 and most cheap ESP32 boards.
    case ch340
    /// WCH CH9102/CH343/CH342: newer WCH bridges on some ESP32 boards.
    case ch9102
    /// Silicon Labs CP210x: Espressif DevKitC and many others.
    case cp210x
    /// FTDI FT232/FT2232 (ESP-WROVER-KIT, ESP-Prog).
    case ftdi
    /// Prolific PL2303. Rare on ESP32 boards.
    case pl2303
    /// The built-in USB-Serial/JTAG of ESP32-C3/S3/C6/H2 (no external bridge,
    /// different reset sequence).
    case espressifUSBJTAG
    /// Native USB CDC of an ESP32-S2/S3 running TinyUSB firmware.
    case espressifCDC
    /// Some other USB serial device (modems, Arduino boards, debug probes).
    case otherUSB
    /// Not USB (built-in UART, Bluetooth, virtual port) or identity unknown.
    case unknown

    public var displayName: String {
        switch self {
        case .ch340: return "CH340"
        case .ch9102: return "CH9102"
        case .cp210x: return "CP210x"
        case .ftdi: return "FTDI"
        case .pl2303: return "PL2303"
        case .espressifUSBJTAG: return "ESP USB-JTAG"
        case .espressifCDC: return "ESP USB"
        case .otherUSB: return "USB serial"
        case .unknown: return "Serial"
        }
    }

    /// How likely this bridge is to be an ESP32 board, highest first.
    public var boardLikelihood: BoardLikelihood {
        switch self {
        case .ch340: return .glanceBoard
        case .ch9102, .cp210x, .espressifUSBJTAG, .espressifCDC: return .esp32Board
        case .ftdi, .pl2303: return .possible
        case .otherUSB, .unknown: return .unlikely
        }
    }

    /// Classifies a USB vendor/product id pair.
    public static func classify(vendorID: UInt16, productID: UInt16) -> SerialBridge {
        switch (vendorID, productID) {
        case (0x1A86, 0x7523), (0x1A86, 0x7522), (0x1A86, 0x5523): return .ch340
        case (0x1A86, 0x55D2), (0x1A86, 0x55D3), (0x1A86, 0x55D4), (0x1A86, 0x55D5), (0x1A86, 0x55D8): return .ch9102
        case (0x1A86, _): return .ch340
        case (0x10C4, 0xEA60), (0x10C4, 0xEA61), (0x10C4, 0xEA63), (0x10C4, 0xEA70), (0x10C4, 0xEA71): return .cp210x
        case (0x0403, 0x6001), (0x0403, 0x6010), (0x0403, 0x6011), (0x0403, 0x6014), (0x0403, 0x6015): return .ftdi
        case (0x067B, 0x2303), (0x067B, 0x23A3), (0x067B, 0x23C3), (0x067B, 0x23D3): return .pl2303
        case (0x303A, 0x1001): return .espressifUSBJTAG
        case (0x303A, _): return .espressifCDC
        default: return .otherUSB
        }
    }
}

/// How much a port looks like a board Glance can drive. Ordered: higher is
/// more likely.
public enum BoardLikelihood: Int, Comparable, Sendable {
    case unlikely = 0
    /// A generic bridge that is sometimes on ESP32 boards.
    case possible = 1
    /// A bridge typical of ESP32 dev boards, but not the one on the ESP32-2432S024.
    case esp32Board = 2
    /// The CH340 used on the ESP32-2432S024.
    case glanceBoard = 3

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A serial port found on this machine.
public struct SerialDevice: Equatable, Hashable, Sendable, Identifiable {
    /// The device node to open, e.g. `/dev/cu.usbserial-1420` or `/dev/ttyUSB0`.
    public var path: String
    /// The node name without `/dev/` and without macOS's `cu.` prefix.
    public var name: String
    /// USB details, when the port is a USB device and they could be read.
    public var usb: USBIdentity?
    public var bridge: SerialBridge
    public var likelihood: BoardLikelihood

    public var id: String { path }

    public init(path: String, name: String? = nil, usb: USBIdentity?) {
        self.path = path
        let base = (path as NSString).lastPathComponent
        self.name = name ?? (base.hasPrefix("cu.") ? String(base.dropFirst(3)) : base)
        self.usb = usb
        self.bridge = usb.map { SerialBridge.classify(vendorID: $0.vendorID, productID: $0.productID) }
            ?? SerialDevice.guessBridge(fromName: self.name)
        // Without USB details a driver-specific name is a hint, never proof.
        self.likelihood = usb != nil ? self.bridge.boardLikelihood : (self.bridge == .unknown ? .unlikely : .possible)
    }

    /// True when this is probably an ESP32 board (any bridge typical of one).
    public var isLikelyBoard: Bool { likelihood >= .esp32Board }

    /// A stable key for "the same board" across replugs: the USB serial
    /// number when the bridge has one, else the USB location, else the path.
    public var stableKey: String {
        if let usb {
            if let serial = usb.serialNumber, !serial.isEmpty { return "\(usb.vidPid)/sn:\(serial)" }
            if let location = usb.location { return "\(usb.vidPid)/loc:\(location)" }
        }
        return path
    }

    /// Without USB details only the node name is left. macOS names nodes after
    /// the driver, so the name still says something about the bridge.
    static func guessBridge(fromName name: String) -> SerialBridge {
        let lower = name.lowercased()
        if lower.hasPrefix("wchusbserial") { return .ch340 }
        if lower.hasPrefix("slab_usbtouart") { return .cp210x }
        if lower.hasPrefix("usbserial") || lower.hasPrefix("ttyusb") || lower.hasPrefix("usbmodem") || lower.hasPrefix("ttyacm") {
            return .otherUSB
        }
        return .unknown
    }

    /// Orders likely boards first, then by name.
    public static func sortedForDisplay(_ devices: [SerialDevice]) -> [SerialDevice] {
        devices.sorted { lhs, rhs in
            if lhs.likelihood != rhs.likelihood { return lhs.likelihood > rhs.likelihood }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
