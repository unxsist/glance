#if os(Windows)
import CGlanceWin
import Foundation
import GlanceCore
import WinSDK

/// The engine's `desk-input` command on Windows: presses keys with
/// `SendInput` and opens things with `ShellExecute`. The deck runs it as a
/// `HostCommand` (`glanced desk-input key ctrl+shift+m`), so desk actions on
/// Windows work like on the other systems: one short process per press,
/// nothing passing through a shell.
public enum WindowsInput {
    /// Runs `desk-input <verb> <argument>`; returns the exit code.
    public static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 2 else { return fail("usage: desk-input open|start|key|type|media|audio|probe|play <argument>") }
        let (verb, argument) = (arguments[0], arguments[1])
        switch verb {
        case "open": return open(argument)
        case "start": return start(argument)
        case "key":
            guard let chord = KeyChord(argument) else { return fail("not a key chord: \(argument)") }
            return press(chord)
        case "type": return type(argument)
        case "media":
            guard let media = MediaKey(rawValue: argument) else { return fail("no media key \(argument)") }
            switch media {
            case .micMute: return toggleMute(capture: true)
            case .brightnessUp, .brightnessDown: return brightness(media == .brightnessUp ? 10 : -10)
            default:
                guard let code = WindowsDeskPlatform.mediaKey(media) else { return fail("no media key \(argument)") }
                return send([key(code, up: false), key(code, up: true)])
            }
        case "audio":
            guard argument == "output" || argument == "input" else { return fail("audio output|input") }
            return audio(capture: argument == "input")
        case "probe":
            guard let probe = DeskProbe(rawValue: argument), probe.isValue else { return fail("no value probe \(argument)") }
            guard let value = value(probe) else { return fail("\(argument): no reading") }
            print(value)
            return 0
        case "play":
            let wide = Array(argument.utf16) + [0]
            return wide.withUnsafeBufferPointer { glance_play_wav($0.baseAddress) } == 0 ? 0 : fail("could not play \(argument)")
        default: return fail("unknown desk-input verb \(verb)")
        }
    }

    // MARK: Audio and displays

    /// Prints the default speaker's or microphone's level as `wpctl` does:
    /// `Volume: 0.45`, with ` [MUTED]` when muted.
    static func audio(capture: Bool) -> Int32 {
        var level: Float = 0
        var muted: Int32 = 0
        let r = glance_audio_read(capture ? 1 : 0, &level, &muted)
        guard r == 0 else { return fail("no default \(capture ? "microphone" : "speaker"): \(Win32.errorText(DWORD(bitPattern: r)))") }
        print(String(format: "Volume: %.2f", level) + (muted != 0 ? " [MUTED]" : ""))
        return 0
    }

    static func toggleMute(capture: Bool) -> Int32 {
        var now: Int32 = 0
        let r = glance_audio_set_mute(capture ? 1 : 0, -1, &now)
        guard r == 0 else { return fail("no default \(capture ? "microphone" : "speaker"): \(Win32.errorText(DWORD(bitPattern: r)))") }
        return 0
    }

    static func brightness(_ delta: Int32) -> Int32 {
        var now: Int32 = -1
        guard glance_brightness_change(delta, &now) > 0 else {
            return fail("no display here lets Windows change its brightness (an external monitor needs DDC/CI turned on)")
        }
        return 0
    }

    // MARK: Live values

    static func value(_ probe: DeskProbe) -> String? {
        switch probe {
        case .load: return cpuBusy().map { "\(Int(($0 * 100).rounded()))%" }
        case .diskFree:
            let drive = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "SYSTEMDRIVE" }?.value ?? "C:"
            var free: ULARGE_INTEGER = ULARGE_INTEGER()
            let ok = Win32.withWide(drive + "\\") { GetDiskFreeSpaceExW($0, &free, nil, nil) }
            return ok ? WindowsDeskPlatform.bytesText(free.QuadPart) : nil
        case .uptime: return WindowsDeskPlatform.uptimeText(Double(GetTickCount64()) / 1000)
        case .ip: return outboundAddress()
        default: return nil
        }
    }

    /// How busy the processors were over a quarter of a second, 0...1.
    static func cpuBusy() -> Double? {
        func sample() -> (busy: UInt64, total: UInt64)? {
            var idle = FILETIME(), kernel = FILETIME(), user = FILETIME()
            guard GetSystemTimes(&idle, &kernel, &user) else { return nil }
            func ticks(_ t: FILETIME) -> UInt64 { UInt64(t.dwHighDateTime) << 32 | UInt64(t.dwLowDateTime) }
            // Kernel time includes the idle time.
            let total = ticks(kernel) + ticks(user)
            return (total - ticks(idle), total)
        }
        guard let a = sample() else { return nil }
        Thread.sleep(forTimeInterval: 0.25)
        guard let b = sample(), b.total > a.total else { return nil }
        return min(1, max(0, Double(b.busy - a.busy) / Double(b.total - a.total)))
    }

    /// The IPv4 address this computer reaches the internet from: the one a
    /// UDP socket "connected" to 1.1.1.1 gets (no packet is sent).
    static func outboundAddress() -> String? {
        WinSock.start()
        let s = WinSDK.socket(AF_INET, Int32(SOCK_DGRAM), Int32(IPPROTO_UDP.rawValue))
        guard s != INVALID_SOCKET else { return nil }
        defer { closesocket(s) }
        var target = sockaddr_in()
        target.sin_family = ADDRESS_FAMILY(AF_INET)
        target.sin_port = UInt16(53).bigEndian
        target.sin_addr.S_un.S_addr = UInt32(0x0101_0101).bigEndian
        var local = sockaddr_in()
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafePointer(to: &target) { t in
            t.withMemoryRebound(to: sockaddr.self, capacity: 1) { WinSDK.connect(s, $0, Int32(MemoryLayout<sockaddr_in>.size)) == 0 }
        } && withUnsafeMutablePointer(to: &local) { l in
            l.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &length) == 0 }
        }
        guard ok else { return nil }
        var buffer = [CChar](repeating: 0, count: 64)
        guard inet_ntop(AF_INET, &local.sin_addr, &buffer, buffer.count) != nil else { return nil }
        let text = String(cString: buffer)
        return text == "0.0.0.0" ? nil : text
    }

    static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }

    // MARK: Opening

    /// A URL, file or folder in its default app. `https://` alone opens
    /// the default browser.
    static func open(_ target: String) -> Int32 {
        if target == "https://" || target == "http://", let browser = associatedProgram("https") {
            return shell(browser, verb: "open")
        }
        return shell(target, verb: "open")
    }

    /// A program by name or path; Windows finds App Paths names
    /// (`chrome`, `spotify`) the way the Run box does.
    static func start(_ program: String) -> Int32 { shell(program, verb: nil) }

    static func shell(_ file: String, verb: String?) -> Int32 {
        let result = Win32.withWide(file) { path in
            if let verb {
                return Win32.withWide(verb) { ShellExecuteW(nil, $0, path, nil, nil, SW_SHOWNORMAL) }
            }
            return ShellExecuteW(nil, nil, path, nil, nil, SW_SHOWNORMAL)
        }
        // ShellExecute's result is an HINSTANCE that is above 32 on success.
        let code = Int(bitPattern: UnsafeRawPointer(result))
        return code > 32 ? 0 : fail("could not open \(file): \(Win32.errorText(DWORD(code)))")
    }

    /// The program Windows opens a URL scheme with.
    static func associatedProgram(_ scheme: String) -> String? {
        var length: DWORD = 1024
        var buffer = [WCHAR](repeating: 0, count: Int(length))
        let status = Win32.withWide(scheme) { s in
            Win32.withWide("open") { verb in
                AssocQueryStringW(ASSOCF(ASSOCF_IS_PROTOCOL), ASSOCSTR_EXECUTABLE, s, verb, &buffer, &length)
            }
        }
        guard status == S_OK else { return nil }
        return Win32.string(buffer)
    }

    // MARK: Keys

    static func key(_ code: UInt16, up: Bool, scan: UInt16 = 0, unicode: Bool = false) -> INPUT {
        var input = INPUT()
        input.type = DWORD(INPUT_KEYBOARD)
        var flags: DWORD = up ? DWORD(KEYEVENTF_KEYUP) : 0
        if unicode { flags |= DWORD(KEYEVENTF_UNICODE) }
        if extended.contains(code) { flags |= DWORD(KEYEVENTF_EXTENDEDKEY) }
        input.ki = KEYBDINPUT(wVk: code, wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: 0)
        return input
    }

    /// Keys that Windows marks as extended (arrows, the navigation block).
    static let extended: Set<UInt16> = [0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x5B, 0x5D, 0x2C]

    /// Presses a chord: modifiers down, the key down and up, modifiers up
    /// in reverse order.
    static func press(_ chord: KeyChord) -> Int32 {
        guard var code = WindowsDeskPlatform.virtualKey(chord.key) else { return fail("no key called \(chord.key) on Windows") }
        var modifiers = chord.modifiers.map(WindowsDeskPlatform.modifierKey)
        if code == 0 {
            // Punctuation: the key that types it on this keyboard layout,
            // with shift or AltGr when the layout needs them.
            let unit = WCHAR(chord.key.utf16.first ?? 0)
            let scan = VkKeyScanW(unit)
            guard scan != -1 else { return fail("this keyboard has no key for \(chord.key)") }
            code = UInt16(scan & 0xFF)
            let shifts = (scan >> 8) & 0xFF
            if shifts & 1 != 0, !modifiers.contains(0x10) { modifiers.append(0x10) }
            if shifts & 2 != 0, !modifiers.contains(0x11) { modifiers.append(0x11) }
            if shifts & 4 != 0, !modifiers.contains(0x12) { modifiers.append(0x12) }
        }
        var inputs = modifiers.map { key($0, up: false) }
        inputs += [key(code, up: false), key(code, up: true)]
        inputs += modifiers.reversed().map { key($0, up: true) }
        return send(inputs)
    }

    /// Types text as Unicode key events, so it does not depend on the
    /// keyboard layout. Line breaks press Enter.
    static func type(_ text: String) -> Int32 {
        var inputs: [INPUT] = []
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                inputs += [key(0x0D, up: false), key(0x0D, up: true)]
                continue
            }
            if scalar == "\r" { continue }
            for unit in String(scalar).utf16 {
                inputs += [key(0, up: false, scan: unit, unicode: true), key(0, up: true, scan: unit, unicode: true)]
            }
        }
        return send(inputs)
    }

    static func send(_ inputs: [INPUT]) -> Int32 {
        guard !inputs.isEmpty else { return 0 }
        var copy = inputs
        let sent = copy.withUnsafeMutableBufferPointer {
            SendInput(UINT($0.count), $0.baseAddress, Int32(MemoryLayout<INPUT>.stride))
        }
        // SendInput refuses input to a window of higher integrity (an
        // elevated app in front) without saying why beyond the count.
        return sent == UINT(inputs.count) ? 0 : fail("Windows did not accept the key presses: \(Win32.lastErrorText())")
    }
}
#endif
