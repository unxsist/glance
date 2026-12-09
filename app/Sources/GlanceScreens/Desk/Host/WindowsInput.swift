#if os(Windows)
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
        guard arguments.count == 2 else { return fail("usage: desk-input open|start|key|type|media <argument>") }
        let (verb, argument) = (arguments[0], arguments[1])
        switch verb {
        case "open": return open(argument)
        case "start": return start(argument)
        case "key":
            guard let chord = KeyChord(argument) else { return fail("not a key chord: \(argument)") }
            return press(chord)
        case "type": return type(argument)
        case "media":
            guard let media = MediaKey(rawValue: argument), let code = WindowsDeskPlatform.mediaKey(media) else {
                return fail("no media key \(argument)")
            }
            return send([key(code, up: false), key(code, up: true)])
        default: return fail("unknown desk-input verb \(verb)")
        }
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
