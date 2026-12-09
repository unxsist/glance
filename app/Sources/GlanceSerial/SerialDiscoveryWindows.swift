#if os(Windows)
import CWindows
import Foundation
import GlanceCore
import WinSDK

// SetupAPI's macros, which the shim does not carry.
private let DIGCF_PRESENT: DWORD = 0x2
private let DICS_FLAG_GLOBAL: DWORD = 0x1
private let DIREG_DEV: DWORD = 0x1
private let SPDRP_DEVICEDESC: DWORD = 0x0
private let SPDRP_HARDWAREID: DWORD = 0x1
private let SPDRP_MFG: DWORD = 0xB
private let SPDRP_LOCATION_INFORMATION: DWORD = 0xD
private let CR_SUCCESS: DWORD = 0

extension SerialDiscovery {
    /// The device setup class "Ports (COM & LPT)", `GUID_DEVCLASS_PORTS`.
    static let portsClass = glance_guid(Data1: 0x4D36_E978, Data2: 0xE325, Data3: 0x11CE,
                                        Data4: (0xBF, 0xC1, 0x08, 0x00, 0x2B, 0xE1, 0x03, 0x18))

    /// The COM ports present now, with the USB device behind each one.
    static func listSetupAPI() -> [SerialDevice] {
        var guid = portsClass
        guard let set = SetupDiGetClassDevsW(&guid, nil, nil, DIGCF_PRESENT), set != Win32.invalidHandle else { return [] }
        defer { _ = SetupDiDestroyDeviceInfoList(set) }
        var devices: [SerialDevice] = []
        var index: DWORD = 0
        while true {
            var info = glance_devinfo_data()
            info.cbSize = DWORD(MemoryLayout<glance_devinfo_data>.size)
            guard SetupDiEnumDeviceInfo(set, index, &info) != 0 else { break }
            index += 1
            // LPT ports share the class; only COM ports are serial.
            guard let port = portName(set, &info), port.uppercased().hasPrefix("COM") else { continue }
            devices.append(SerialDevice(path: port, name: port, usb: usbIdentity(set, &info)))
        }
        return devices
    }

    /// `PortName` from the device's own registry key (`COM3`).
    private static func portName(_ set: UnsafeMutableRawPointer, _ info: inout glance_devinfo_data) -> String? {
        // KEY_READ, a macro Swift does not import.
        let keyRead: REGSAM = 0x2_0019
        guard let raw = SetupDiOpenDevRegKey(set, &info, DICS_FLAG_GLOBAL, 0, DIREG_DEV, keyRead),
              raw != Win32.invalidHandle else { return nil }
        let key = HKEY(OpaquePointer(raw))
        defer { RegCloseKey(key) }
        var buffer = [WCHAR](repeating: 0, count: 64)
        var size = DWORD(buffer.count * MemoryLayout<WCHAR>.size)
        var type: DWORD = 0
        let status = buffer.withUnsafeMutableBytes { raw in
            Win32.withWide("PortName") {
                RegQueryValueExW(key, $0, nil, &type, raw.baseAddress!.assumingMemoryBound(to: BYTE.self), &size)
            }
        }
        guard status == ERROR_SUCCESS, type == DWORD(REG_SZ) else { return nil }
        let name = Win32.string(buffer).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// A string property of the device (`SPDRP_*`), the first string of a
    /// multi-string one.
    private static func property(_ set: UnsafeMutableRawPointer, _ info: inout glance_devinfo_data, _ which: DWORD) -> String? {
        var buffer = [WCHAR](repeating: 0, count: 512)
        var type: DWORD = 0
        let ok = buffer.withUnsafeMutableBytes { raw in
            SetupDiGetDeviceRegistryPropertyW(set, &info, which, &type, raw.baseAddress!.assumingMemoryBound(to: BYTE.self),
                                              DWORD(raw.count), nil)
        }
        guard ok != 0 else { return nil }
        let text = Win32.string(buffer).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// The instance id of a device node (`USB\VID_1A86&PID_7523\5&1C4A4B3B&0&2`).
    private static func instanceID(_ node: DWORD) -> String? {
        var buffer = [WCHAR](repeating: 0, count: 256)
        guard CM_Get_Device_IDW(node, &buffer, ULONG(buffer.count), 0) == CR_SUCCESS else { return nil }
        return Win32.string(buffer)
    }

    /// The USB device a COM port belongs to: the port itself (a CH340's port
    /// is the USB device), or the nearest ancestor that is a whole USB device
    /// (an interface of a composite device, an FTDI bus port).
    private static func usbIdentity(_ set: UnsafeMutableRawPointer, _ info: inout glance_devinfo_data) -> USBIdentity? {
        var node = info.DevInst
        var usbID: String?
        for _ in 0..<4 {
            guard let id = instanceID(node) else { break }
            if isUSBDeviceInstance(id) { usbID = id; break }
            var parent: DWORD = 0
            guard CM_Get_Parent(&parent, node, 0) == CR_SUCCESS else { break }
            node = parent
        }
        let hardware = property(set, &info, SPDRP_HARDWAREID)
        guard let ids = usbID.flatMap(windowsVendorProduct) ?? hardware.flatMap(windowsVendorProduct) else { return nil }
        let serial = usbID.flatMap { windowsSerialNumber(instanceID: $0) }
        // Without a serial number, Windows names the device after the hub
        // and socket it sits in, so that part tells two boards apart.
        let location = usbID.flatMap { $0.split(separator: "\\").last.map(String.init) }
        return USBIdentity(vendorID: ids.vendorID, productID: ids.productID, serialNumber: serial,
                           manufacturer: property(set, &info, SPDRP_MFG),
                           product: property(set, &info, SPDRP_DEVICEDESC),
                           location: serial == nil ? location : property(set, &info, SPDRP_LOCATION_INFORMATION) ?? location)
    }
}
#endif
