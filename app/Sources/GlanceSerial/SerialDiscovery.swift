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
public enum SerialDiscovery {
    /// Lists the serial ports on this machine, likely boards first.
    public static func list() -> [SerialDevice] {
        #if canImport(IOKit)
        return SerialDevice.sortedForDisplay(listIOKit())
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
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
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
