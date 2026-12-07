import Foundation

/// A serial device node that might be a Glance board.
public struct SerialPortInfo: Equatable, Hashable, Sendable, Identifiable {
    public var path: String
    /// Device name without the `/dev/cu.` prefix, e.g. `usbserial-1420`.
    public var name: String
    /// True when the name looks like a USB-serial bridge (the boards use a CH340).
    public var likelyBoard: Bool

    public var id: String { path }

    public init(path: String, name: String, likelyBoard: Bool) {
        self.path = path
        self.name = name
        self.likelyBoard = likelyBoard
    }
}

public enum SerialPorts {
    /// Name fragments macOS gives USB-serial bridges. The CH340 on the
    /// ESP32-2432S024 shows up as `usbserial-*` with Apple's built-in driver
    /// and as `wchusbserial*` with WCH's own driver.
    static let boardHints = ["usbserial", "wchusbserial", "usbmodem", "SLAB_USBtoUART"]

    /// Lists call-out serial devices (`cu.*`), likely boards first.
    public static func list(devDirectory: String = "/dev") -> [SerialPortInfo] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: devDirectory)) ?? []
        return entries
            .filter { $0.hasPrefix("cu.") }
            .map { entry -> SerialPortInfo in
                let name = String(entry.dropFirst(3))
                let likely = boardHints.contains { name.localizedCaseInsensitiveContains($0) }
                return SerialPortInfo(path: "\(devDirectory)/\(entry)", name: name, likelyBoard: likely)
            }
            .sorted { lhs, rhs in
                if lhs.likelyBoard != rhs.likelyBoard { return lhs.likelyBoard }
                return lhs.name < rhs.name
            }
    }
}
