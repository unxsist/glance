import Foundation

#if canImport(IOKit)
import IOKit
#endif

/// Finds serial ports and the USB devices behind them.
///
/// - macOS: walks the IORegistry for `IOSerialBSDClient` services and reads
///   USB properties from their parents. Only call-out nodes (`/dev/cu.*`) are
///   listed; `tty.*` nodes wait for carrier on open.
/// - Linux: walks `/sys/class/tty` and lists ttys whose device sits on USB
///   (ttyUSB*, ttyACM*). Built-in UARTs are skipped.
/// - Windows: asks SetupAPI for the present devices of the Ports class and
///   reads each one's COM name and the USB device above it
///   (`SerialDiscoveryWindows.swift`).
public enum SerialDiscovery {
    /// Lists the serial ports on this machine, likely boards first.
    public static func list() -> [SerialDevice] {
        #if canImport(IOKit)
        return SerialDevice.sortedForDisplay(listIOKit())
        #elseif os(Windows)
        return SerialDevice.sortedForDisplay(listSetupAPI())
        #else
        return SerialDevice.sortedForDisplay(listSysfs())
        #endif
    }

    // MARK: Linux sysfs

    /// Lists USB serial ports from a sysfs tree. The roots are parameters so
    /// tests can point them at a fixture tree.
    public static func listSysfs(sysRoot: String = "/sys", devRoot: String = "/dev") -> [SerialDevice] {
        let fm = FileManager.default
        let classDir = sysRoot + "/class/tty"
        guard let names = try? fm.contentsOfDirectory(atPath: classDir) else { return [] }
        var devices: [SerialDevice] = []
        for name in names {
            let deviceLink = "\(classDir)/\(name)/device"
            guard let resolved = resolve(deviceLink),
                  let usbDir = usbDeviceDirectory(above: resolved, sysRoot: sysRoot),
                  let usb = readUSBIdentity(usbDir) else { continue }
            devices.append(SerialDevice(path: "\(devRoot)/\(name)", name: name, usb: usb))
        }
        return devices
    }

    private static func resolve(_ path: String) -> String? {
        #if os(Windows)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        #else
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
        #endif
    }

    // MARK: Windows device ids

    /// The USB vendor and product id in a Windows hardware or instance id:
    /// `USB\VID_1A86&PID_7523&REV_0264`, `USB\VID_303A&PID_1001&MI_00\...`,
    /// `FTDIBUS\VID_0403+PID_6001+A50285BIA\0000`.
    public static func windowsVendorProduct(_ id: String) -> (vendorID: UInt16, productID: UInt16)? {
        let upper = id.uppercased()
        func hex(after key: String) -> UInt16? {
            guard let range = upper.range(of: key) else { return nil }
            let digits = upper[range.upperBound...].prefix(4)
            return digits.count == 4 ? UInt16(digits, radix: 16) : nil
        }
        guard let vid = hex(after: "VID_"), let pid = hex(after: "PID_") else { return nil }
        return (vid, pid)
    }

    /// The USB serial number in the instance id of a USB device
    /// (`USB\VID_1A86&PID_55D4\5A7B012345`), or nil when Windows made the
    /// last part up from the socket because the device has no serial number
    /// (`USB\VID_1A86&PID_7523\5&1C4A4B3B&0&2`: it holds `&`).
    public static func windowsSerialNumber(instanceID id: String) -> String? {
        let parts = id.split(separator: "\\")
        guard parts.count >= 3, parts[0].uppercased() == "USB", !parts[1].uppercased().contains("&MI_") else { return nil }
        let last = parts[parts.count - 1]
        return last.isEmpty || last.contains("&") ? nil : String(last)
    }

    /// True for the instance id of a whole USB device, not one of its
    /// interfaces (`&MI_xx`).
    public static func isUSBDeviceInstance(_ id: String) -> Bool {
        let parts = id.split(separator: "\\")
        return parts.count >= 3 && parts[0].uppercased() == "USB" && !parts[1].uppercased().contains("&MI_")
    }

    /// Walks up from the tty's device (a USB interface, or a usb-serial port
    /// below one) to the USB device, the first directory with `idVendor`.
    private static func usbDeviceDirectory(above path: String, sysRoot: String) -> String? {
        let fm = FileManager.default
        let stop = resolve(sysRoot) ?? sysRoot
        var dir = path
        for _ in 0..<6 {
            if fm.fileExists(atPath: dir + "/idVendor") { return dir }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent.count <= stop.count { return nil }
            dir = parent
        }
        return nil
    }

    private static func readUSBIdentity(_ dir: String) -> USBIdentity? {
        func text(_ file: String) -> String? {
            guard let raw = try? String(contentsOfFile: "\(dir)/\(file)", encoding: .utf8) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let vid = text("idVendor").flatMap({ UInt16($0, radix: 16) }),
              let pid = text("idProduct").flatMap({ UInt16($0, radix: 16) }) else { return nil }
        return USBIdentity(vendorID: vid, productID: pid, serialNumber: text("serial"),
                           manufacturer: text("manufacturer"), product: text("product"),
                           location: (dir as NSString).lastPathComponent)
    }

    // MARK: macOS IOKit

    #if canImport(IOKit)
    /// `kIOSerialBSDServiceValue` and friends; the C macros are not imported.
    static let serialServiceClass = "IOSerialBSDClient"

    static func listIOKit() -> [SerialDevice] {
        guard let matching = IOServiceMatching(serialServiceClass) else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var devices: [SerialDevice] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let path = stringProperty(service, "IOCalloutDevice", searchParents: false) else { continue }
            devices.append(SerialDevice(path: path, usb: usbIdentity(of: service)))
        }
        return devices
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String, searchParents: Bool) -> AnyObject? {
        if searchParents {
            return IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                                   IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        }
        return IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func stringProperty(_ entry: io_registry_entry_t, _ key: String, searchParents: Bool = true) -> String? {
        property(entry, key, searchParents: searchParents) as? String
    }

    private static func intProperty(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        (property(entry, key, searchParents: true) as? NSNumber)?.intValue
    }

    /// USB properties live on the IOUSBHostDevice a few levels above the
    /// serial service; the recursive parent search finds the nearest one.
    private static func usbIdentity(of service: io_registry_entry_t) -> USBIdentity? {
        guard let vid = intProperty(service, "idVendor"), let pid = intProperty(service, "idProduct") else { return nil }
        let location = intProperty(service, "locationID").map { String(format: "0x%08x", $0) }
        return USBIdentity(
            vendorID: UInt16(truncatingIfNeeded: vid), productID: UInt16(truncatingIfNeeded: pid),
            serialNumber: stringProperty(service, "USB Serial Number") ?? stringProperty(service, "kUSBSerialNumberString"),
            manufacturer: stringProperty(service, "USB Vendor Name") ?? stringProperty(service, "kUSBVendorString"),
            product: stringProperty(service, "USB Product Name") ?? stringProperty(service, "kUSBProductString"),
            location: location)
    }
    #endif
}
