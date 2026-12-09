#if os(Windows)
import Foundation
import WinSDK

// The few POSIX names the engine's process and pipe code uses, in the
// shapes Glibc and Darwin give them, so that code compiles unchanged on
// Windows. The C runtime has `read`, `write` and `close` with 32-bit counts;
// these take and return `Int` like `ssize_t`.

public typealias pid_t = Int32

/// Sleeps the calling thread for at least `microseconds` (rounded up to whole
/// milliseconds, the resolution of `Sleep`).
@discardableResult
public func usleep(_ microseconds: UInt32) -> Int32 {
    Sleep(DWORD((UInt64(microseconds) + 999) / 1000))
    return 0
}

/// Reads up to `count` bytes from a C runtime descriptor.
public func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    Int(_read(fd, buffer, UInt32(clamping: count)))
}

/// Writes up to `count` bytes to a C runtime descriptor.
public func write(_ fd: Int32, _ buffer: UnsafeRawPointer?, _ count: Int) -> Int {
    Int(_write(fd, buffer, UInt32(clamping: count)))
}

/// A C runtime descriptor for a pipe handle; the descriptor owns the handle
/// from then on (`close` closes both). -1 for a nil handle.
public func descriptor(owning handle: HANDLE?, writable: Bool) -> Int32 {
    guard let handle else { return -1 }
    return _open_osfhandle(Int(bitPattern: handle), (writable ? _O_WRONLY : _O_RDONLY) | _O_BINARY)
}

/// The pipe handle behind a C runtime descriptor, still owned by it.
public func pipeHandle(_ fd: Int32) -> HANDLE? {
    let raw = _get_osfhandle(fd)
    return raw == -1 ? nil : HANDLE(bitPattern: raw)
}
/// Reads a line from the console without showing it, after writing
/// `prompt`, the way `getpass` does elsewhere. The result stays valid until
/// the next call. Nil when standard input is not a console.
public func getpass(_ prompt: String) -> UnsafeMutablePointer<CChar>? {
    guard let input = GetStdHandle(STD_INPUT_HANDLE), input != INVALID_HANDLE_VALUE else { return nil }
    var mode: DWORD = 0
    guard GetConsoleMode(input, &mode) else { return nil }
    FileHandle.standardError.write(Data(prompt.utf8))
    SetConsoleMode(input, mode & ~DWORD(ENABLE_ECHO_INPUT))
    defer {
        SetConsoleMode(input, mode)
        FileHandle.standardError.write(Data("\n".utf8))
    }
    var units: [WCHAR] = []
    var buffer = [WCHAR](repeating: 0, count: 256)
    while true {
        var read: DWORD = 0
        guard ReadConsoleW(input, &buffer, DWORD(buffer.count), &read, nil), read > 0 else { break }
        units += buffer[0..<Int(read)]
        if units.contains(0x0A) || units.contains(0x0D) { break }
    }
    while let last = units.last, last == 0x0A || last == 0x0D { units.removeLast() }
    if let cut = units.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) { units.removeSubrange(cut...) }
    passwordLock.lock()
    defer { passwordLock.unlock() }
    free(passwordBuffer)
    passwordBuffer = strdup(String(decoding: units, as: UTF16.self))
    return passwordBuffer
}

private let passwordLock = NSLock()
nonisolated(unsafe) private var passwordBuffer: UnsafeMutablePointer<CChar>?

/// Sets an environment variable for this process (and what it starts),
/// where `ProcessInfo` reads it as well as the C runtime.
@discardableResult
public func setenv(_ name: String, _ value: String, _ overwrite: Int32) -> Int32 {
    if overwrite == 0, ProcessInfo.processInfo.environment[name] != nil { return 0 }
    let ok = Win32.withWide(name) { n in Win32.withWide(value) { SetEnvironmentVariableW(n, $0) } }
    _ = _putenv_s(name, value)
    return ok ? 0 : -1
}
#endif
