#if os(Windows)
import Foundation
import WinSDK

/// Small pieces of Win32 that several modules need: error text, UTF-16
/// strings for the `W` calls, and Winsock.
public enum Win32 {
    /// `INVALID_HANDLE_VALUE`, a macro Swift does not import.
    public static let invalidHandle = HANDLE(bitPattern: -1)

    /// The system's text for a Win32 error code, without the trailing newline.
    public static func errorText(_ code: DWORD) -> String {
        var buffer: LPWSTR?
        let flags = DWORD(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS)
        let length = withUnsafeMutablePointer(to: &buffer) {
            $0.withMemoryRebound(to: WCHAR.self, capacity: 1) {
                FormatMessageW(flags, nil, code, 0, $0, 0, nil)
            }
        }
        guard length > 0, let buffer else { return "error \(code)" }
        defer { LocalFree(buffer) }
        let text = String(decoding: UnsafeBufferPointer(start: buffer, count: Int(length)), as: UTF16.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines) + " (\(code))"
    }

    /// The text for `GetLastError()`.
    public static func lastErrorText() -> String { errorText(GetLastError()) }

    /// Calls `body` with a NUL-terminated UTF-16 copy of `string`.
    public static func withWide<T>(_ string: String, _ body: (UnsafePointer<WCHAR>) throws -> T) rethrows -> T {
        try string.withCString(encodedAs: UTF16.self) { try body($0) }
    }

    /// A string from a NUL-terminated UTF-16 buffer.
    public static func string(_ buffer: UnsafePointer<WCHAR>) -> String {
        String(decodingCString: buffer, as: UTF16.self)
    }

    /// A string from a UTF-16 array that may hold a NUL before its end.
    public static func string(_ buffer: [WCHAR]) -> String {
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<end], as: UTF16.self)
    }

    /// This computer's DNS host name (what `gethostname` gives elsewhere).
    public static func hostName() -> String? {
        var size: DWORD = 0
        _ = GetComputerNameExW(ComputerNameDnsHostname, nil, &size)
        guard size > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(size) + 1)
        guard GetComputerNameExW(ComputerNameDnsHostname, &buffer, &size) else { return nil }
        let name = string(buffer)
        return name.isEmpty ? nil : name
    }

    /// Asks for 1 ms timer resolution in this process (since Windows 10
    /// 2004 it applies to this process only): sleeps and timed waits then
    /// end within a millisecond instead of on the 15.6 ms tick. Dispatch's
    /// timers do not follow it; see `preciseAsyncAfter`. Once.
    public static func fineTimers() { _ = fineTimersOnce }
    private static let fineTimersOnce: Bool = timeBeginPeriod(1) == 0

    /// True while a process with this id exists (signal 0 on POSIX).
    public static func processExists(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else {
            // Access denied still means it exists.
            return GetLastError() == DWORD(ERROR_ACCESS_DENIED)
        }
        defer { CloseHandle(process) }
        var code: DWORD = 0
        guard GetExitCodeProcess(process, &code) else { return true }
        return code == DWORD(STILL_ACTIVE)
    }

    /// The executable name (for example `claude.exe`) and the parent of
    /// `pid`, from a process snapshot; nil when there is no such process.
    public static func processEntry(_ pid: Int32) -> (name: String, parent: Int32)? {
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard let snapshot, snapshot != invalidHandle else { return nil }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        guard Process32FirstW(snapshot, &entry) else { return nil }
        repeat {
            if entry.th32ProcessID == DWORD(bitPattern: pid) {
                let name = withUnsafeBytes(of: entry.szExeFile) { raw in
                    string(Array(raw.bindMemory(to: WCHAR.self)))
                }
                return (name, Int32(bitPattern: entry.th32ParentProcessID))
            }
        } while Process32NextW(snapshot, &entry)
        return nil
    }

    /// This process's id.
    public static var currentProcess: Int32 { Int32(bitPattern: GetCurrentProcessId()) }

    /// Appends `bytes` to `path` (created if missing) in one write. Opened
    /// with append-only access, so lines from processes writing at once stay
    /// whole, as with O_APPEND.
    public static func append(_ bytes: [UInt8], to path: String) {
        let handle = withWide(path) {
            CreateFileW($0, DWORD(FILE_APPEND_DATA), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != invalidHandle else { return }
        defer { CloseHandle(handle) }
        var written: DWORD = 0
        _ = bytes.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
    }

    /// Moves `source` over `destination` in one step, replacing it (what
    /// `rename` does on POSIX). Nil on success, else the error text.
    public static func replaceFile(_ source: String, with destination: String) -> String? {
        let ok = withWide(source) { from in
            withWide(destination) { to in
                MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
            }
        }
        return ok ? nil : lastErrorText()
    }

    /// Deletes a file. Nil on success or when it was already gone, else the
    /// error text.
    public static func removeFile(_ path: String) -> String? {
        if withWide(path, { DeleteFileW($0) }) { return nil }
        let error = GetLastError()
        if error == DWORD(ERROR_FILE_NOT_FOUND) || error == DWORD(ERROR_PATH_NOT_FOUND) { return nil }
        return errorText(error)
    }

    /// `path` as one word that cmd.exe and PowerShell both run as a command
    /// without quotes: unchanged when it has no character either shell
    /// treats specially, else its 8.3 short form (which has no spaces) when
    /// the volume keeps one. Nil when neither works.
    public static func commandWord(_ path: String) -> String? {
        HostPaths.commandWord(path) { path in
            let size = withWide(path) { GetShortPathNameW($0, nil, 0) }
            guard size > 0 else { return nil }
            var buffer = [WCHAR](repeating: 0, count: Int(size) + 1)
            let written = withWide(path) { GetShortPathNameW($0, &buffer, DWORD(buffer.count)) }
            return written > 0 ? string(buffer) : nil
        }
    }

    /// Why others than this user could change `path`, or nil when only the
    /// user (with SYSTEM and Administrators, as on every Windows profile)
    /// can. The Windows form of "owned by someone else, or writable by group
    /// or others": the owner must be this user or Administrators, and no
    /// entry may give write access to Everyone, Authenticated Users, Users
    /// or Guests. Nil also when the file cannot be read.
    public static func othersMayWrite(_ path: String) -> String? {
        othersMay(path, DWORD(FILE_WRITE_DATA) | DWORD(FILE_APPEND_DATA) | DWORD(WRITE_DAC) | DWORD(WRITE_OWNER) | DWORD(DELETE), "write")
    }

    /// Why others than this user could read `path` (a file of keys), or nil:
    /// the same test as `othersMayWrite`, for read access.
    public static func othersMayRead(_ path: String) -> String? {
        othersMay(path, DWORD(FILE_READ_DATA), "read")
    }

    private static func othersMay(_ path: String, _ mask: DWORD, _ verb: String) -> String? {
        var owner: PSID?
        var dacl: PACL?
        var descriptor: PSECURITY_DESCRIPTOR?
        let status = withWide(path) {
            GetNamedSecurityInfoW($0, SE_FILE_OBJECT, SECURITY_INFORMATION(OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION),
                                  &owner, nil, &dacl, nil, &descriptor)
        }
        guard status == ERROR_SUCCESS else { return nil }
        defer { LocalFree(descriptor) }
        if let owner, !isCurrentUser(owner), !isWellKnown(owner, WinBuiltinAdministratorsSid), !isWellKnown(owner, WinLocalSystemSid) {
            return "owned by another user"
        }
        guard let dacl else { return "has no access list, so anyone may \(verb) it" }
        for (kind, name) in [(WinWorldSid, "everyone"), (WinAuthenticatedUserSid, "all signed-in users"),
                             (WinBuiltinUsersSid, "all users"), (WinBuiltinGuestsSid, "guests")] {
            var size = DWORD(68)  // SECURITY_MAX_SID_SIZE
            let sid = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
            defer { sid.deallocate() }
            guard CreateWellKnownSid(kind, nil, sid, &size) else { continue }
            var trustee = TRUSTEE_W()
            BuildTrusteeWithSidW(&trustee, sid)
            var rights: ACCESS_MASK = 0
            if GetEffectiveRightsFromAclW(dacl, &trustee, &rights) == ERROR_SUCCESS, rights & mask != 0 {
                return "\(verb == "write" ? "writable" : "readable") by \(name)"
            }
        }
        return nil
    }

    private static func isWellKnown(_ sid: PSID, _ kind: WELL_KNOWN_SID_TYPE) -> Bool {
        IsWellKnownSid(sid, kind)
    }

    private static func isCurrentUser(_ sid: PSID) -> Bool {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return false }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { return false }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { buffer.deallocate() }
        guard GetTokenInformation(token, TokenUser, buffer, size, &size) else { return false }
        let user = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee
        return EqualSid(user.User.Sid, sid)
    }

    /// Creates `path` (it must not exist) holding `data`, with an access
    /// list of its own from the first moment: this user, SYSTEM and
    /// Administrators, nothing inherited. The Windows form of
    /// `open(path, O_CREAT | O_EXCL, 0o600)`. Nil on success, else the
    /// error text.
    public static func createPrivateFile(_ path: String, _ data: Data) -> String? {
        guard let descriptor = privateDescriptor() else { return "no access list for this user" }
        defer { LocalFree(descriptor) }
        var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                             lpSecurityDescriptor: descriptor, bInheritHandle: false)
        let handle = withWide(path) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, &attributes, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != invalidHandle else { return lastErrorText() }
        defer { CloseHandle(handle) }
        let ok = data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                var written: DWORD = 0
                let chunk = DWORD(min(raw.count - offset, 1 << 20))
                guard WriteFile(handle, raw.baseAddress! + offset, chunk, &written, nil), written > 0 else { return false }
                offset += Int(written)
            }
            return FlushFileBuffers(handle)
        }
        return ok ? nil : lastErrorText()
    }

    /// Gives an existing `path` the access list `createPrivateFile` gives,
    /// replacing what it had or inherited. Nil on success, else the error text.
    public static func makePrivate(_ path: String) -> String? {
        guard let descriptor = privateDescriptor() else { return "no access list for this user" }
        defer { LocalFree(descriptor) }
        var present: WindowsBool = false
        var defaulted: WindowsBool = false
        var dacl: PACL?
        guard GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted), present.boolValue, let dacl else {
            return lastErrorText()
        }
        var name = Array(path.utf16) + [0]
        // DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION:
        // the list given, and nothing inherited from the folder.
        let status = name.withUnsafeMutableBufferPointer {
            SetNamedSecurityInfoW($0.baseAddress, SE_FILE_OBJECT, SECURITY_INFORMATION(DACL_SECURITY_INFORMATION) | 0x8000_0000,
                                  nil, nil, dacl, nil)
        }
        return status == ERROR_SUCCESS ? nil : errorText(status)
    }

    /// This user, SYSTEM and Administrators with full access, protected
    /// from inheritance. Free with LocalFree.
    private static func privateDescriptor() -> PSECURITY_DESCRIPTOR? {
        guard let user = currentUserSID() else { return nil }
        var descriptor: PSECURITY_DESCRIPTOR?
        let made = withWide("D:P(A;;FA;;;\(user))(A;;FA;;;SY)(A;;FA;;;BA)") {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }
        return made ? descriptor : nil
    }

    /// This user's SID as text (S-1-5-21-...).
    private static func currentUserSID() -> String? {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { return nil }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { buffer.deallocate() }
        guard GetTokenInformation(token, TokenUser, buffer, size, &size) else { return nil }
        let user = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee
        var text: LPWSTR?
        guard ConvertSidToStringSidW(user.User.Sid, &text), let text else { return nil }
        defer { LocalFree(text) }
        return string(text)
    }

    /// True when standard input is a console a person can type into.
    public static var stdinIsConsole: Bool {
        guard let input = GetStdHandle(STD_INPUT_HANDLE), input != invalidHandle else { return false }
        var mode: DWORD = 0
        return GetConsoleMode(input, &mode)
    }

    /// Runs `handler` once when the console asks this process to stop (Ctrl-C,
    /// Ctrl-Break, the console window closing, log-off or shutdown), the
    /// Windows counterpart of SIGINT/SIGTERM/SIGHUP. The handler runs on a
    /// thread of its own; the process ends when it returns or calls `exit`.
    public static func onConsoleStop(_ handler: @escaping @Sendable (String) -> Void) {
        let shared = ConsoleStopHandlers.shared
        shared.lock.lock()
        shared.handlers.append(handler)
        let install = !shared.installed
        shared.installed = true
        shared.lock.unlock()
        if install { SetConsoleCtrlHandler(consoleStop, true) }
    }
}

private final class ConsoleStopHandlers: @unchecked Sendable {
    static let shared = ConsoleStopHandlers()
    let lock = NSLock()
    var handlers: [@Sendable (String) -> Void] = []
    var installed = false
    var fired = false
}

private func consoleStop(_ kind: DWORD) -> WindowsBool {
    let name: String
    switch Int32(kind) {
    case CTRL_C_EVENT: name = "Ctrl-C"
    case CTRL_BREAK_EVENT: name = "Ctrl-Break"
    case CTRL_CLOSE_EVENT: name = "console closed"
    case CTRL_LOGOFF_EVENT: name = "log-off"
    case CTRL_SHUTDOWN_EVENT: name = "shutdown"
    default: return false
    }
    let shared = ConsoleStopHandlers.shared
    shared.lock.lock()
    let first = !shared.fired
    shared.fired = true
    let handlers = shared.handlers
    shared.lock.unlock()
    guard first else { return true }
    for handler in handlers { handler(name) }
    // Windows ends the process when this returns for a close, log-off or
    // shutdown; give the handlers' cleanup the few seconds it allows.
    if kind == DWORD(CTRL_CLOSE_EVENT) || kind == DWORD(CTRL_LOGOFF_EVENT) || kind == DWORD(CTRL_SHUTDOWN_EVENT) {
        Sleep(4000)
    }
    return true
}

/// Winsock with descriptors kept as `Int32`, so socket code shares its
/// types with POSIX. A `SOCKET` is a kernel handle, and Windows documents
/// that only the low 32 bits of a handle are significant (64-bit Windows
/// keeps handles 32-bit for interoperability with 32-bit processes), so
/// truncating to `Int32` and sign-extending back is lossless.
public enum WinSock {
    private static let started: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()

    /// Starts Winsock once per process. Every socket call site calls this first.
    @discardableResult
    public static func start() -> Bool { started }

    public static func socket(_ fd: Int32) -> SOCKET { SOCKET(UInt64(bitPattern: Int64(fd))) }

    public static func descriptor(_ socket: SOCKET) -> Int32 {
        socket == INVALID_SOCKET ? -1 : Int32(truncatingIfNeeded: Int64(bitPattern: UInt64(socket)))
    }

    /// `WSAGetLastError()`, the Winsock `errno`.
    public static var lastError: Int32 { WSAGetLastError() }

    public static func errorText(_ code: Int32) -> String { Win32.errorText(DWORD(bitPattern: code)) }

    /// A TCP port on 127.0.0.1 that nothing listens on right now (the
    /// system's pick), or nil.
    public static func freeLoopbackPort() -> UInt16? {
        start()
        let s = WinSDK.socket(AF_INET, Int32(SOCK_STREAM), 0)
        guard s != INVALID_SOCKET else { return nil }
        defer { closesocket(s) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, length) == 0 && getsockname(s, $0, &length) == 0 }
        }
        return ok ? UInt16(bigEndian: address.sin_port) : nil
    }

    /// Connects `s` to `address` within `timeout` seconds; 0 when connected,
    /// else the Winsock error. A blocking `connect` ignores socket timeouts
    /// on Windows, and to a closed port on this computer it retries the SYN
    /// for about two seconds before it gives up; this one asks loopback for
    /// no retries (`SIO_TCP_INITIAL_RTO`), so "nobody listens" is immediate.
    public static func connect(_ s: SOCKET, _ address: UnsafePointer<sockaddr>, _ length: Int32, timeout: Double) -> Int32 {
        if isLoopback(address) {
            // TCP_INITIAL_RTO_PARAMETERS { USHORT Rtt; UCHAR MaxSynRetransmissions }:
            // the system's RTT, and TCP_INITIAL_RTO_NO_SYN_RETRANSMISSIONS.
            var parameters: (UInt16, UInt8, UInt8) = (0xFFFF, 0xFE, 0)
            var returned: DWORD = 0
            _ = WSAIoctl(s, DWORD(0x9800_0011), &parameters, DWORD(MemoryLayout.size(ofValue: parameters)), nil, 0, &returned, nil, nil)
        }
        var nonBlocking: u_long = 1
        guard ioctlsocket(s, FIONBIO_, &nonBlocking) == 0 else { return lastError }
        defer {
            var blocking: u_long = 0
            _ = ioctlsocket(s, FIONBIO_, &blocking)
        }
        if WinSDK.connect(s, address, length) == 0 { return 0 }
        let started = lastError
        guard started == WSAEWOULDBLOCK else { return started }
        // `select` rather than WSAPoll: older Windows 10 never reports a
        // failed connect to WSAPoll.
        var writable = fd_set(), failed = fd_set()
        writable.fd_count = 1
        writable.fd_array.0 = s
        failed.fd_count = 1
        failed.fd_array.0 = s
        let seconds = max(0.001, timeout)
        var limit = timeval(tv_sec: Int32(seconds), tv_usec: Int32((seconds - Double(Int32(seconds))) * 1_000_000))
        let ready = select(0, nil, &writable, &failed, &limit)
        if ready == 0 { return Int32(WSAETIMEDOUT) }
        if ready < 0 { return lastError }
        var code: Int32 = 0
        var size = Int32(MemoryLayout<Int32>.size)
        let read = withUnsafeMutablePointer(to: &code) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { getsockopt(s, SOL_SOCKET, SO_ERROR, $0, &size) }
        }
        if read != 0 { return lastError }
        if code != 0 { return code }
        return failed.fd_count > 0 && writable.fd_count == 0 ? Int32(WSAECONNREFUSED) : 0
    }

    /// True for 127.0.0.0/8 and ::1.
    static func isLoopback(_ address: UnsafePointer<sockaddr>) -> Bool {
        switch Int32(address.pointee.sa_family) {
        case AF_INET:
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.S_un.S_addr) >> 24 == 127
            }
        case AF_INET6:
            return address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in
                withUnsafeBytes(of: p.pointee.sin6_addr) { bytes in bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1 }
            }
        default:
            return false
        }
    }

    /// Waits up to `timeoutMs` (-1: forever) for the descriptors; returns
    /// `poll`'s result and fills in `revents`. Wraps `WSAPoll`.
    public static func poll(_ fds: inout [(fd: Int32, events: Int16, revents: Int16)], _ timeoutMs: Int32) -> Int32 {
        var list = fds.map { WSAPOLLFD(fd: socket($0.fd), events: $0.events, revents: 0) }
        let result = WSAPoll(&list, ULONG(list.count), timeoutMs)
        for i in fds.indices { fds[i].revents = list[i].revents }
        return result
    }

    /// A UDP socket on loopback that is connected to itself: `wake` sends it
    /// a byte, and a `poll` that includes it returns. The Windows stand-in
    /// for the self-pipe trick, since `WSAPoll` takes only sockets.
    public final class Waker: @unchecked Sendable {
        public let fd: Int32
        private let lock = NSLock()
        private var closed = false

        public init?() {
            WinSock.start()
            let s = WinSDK.socket(AF_INET, Int32(SOCK_DGRAM), Int32(IPPROTO_UDP.rawValue))
            guard s != INVALID_SOCKET else { return nil }
            var address = sockaddr_in()
            address.sin_family = ADDRESS_FAMILY(AF_INET)
            address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
            var length = Int32(MemoryLayout<sockaddr_in>.size)
            let ok = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { a -> Bool in
                    bind(s, a, length) == 0 && getsockname(s, a, &length) == 0 && WinSDK.connect(s, a, length) == 0
                }
            }
            var nonBlocking: u_long = 1
            guard ok, ioctlsocket(s, FIONBIO_, &nonBlocking) == 0 else {
                closesocket(s)
                return nil
            }
            fd = WinSock.descriptor(s)
        }

        public func wake() {
            lock.lock()
            defer { lock.unlock() }
            guard !closed else { return }
            var byte: UInt8 = 1
            _ = withUnsafePointer(to: &byte) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) { send(WinSock.socket(fd), $0, 1, 0) }
            }
        }

        /// Reads every wake byte that is waiting.
        public func drain() {
            var sink = [CChar](repeating: 0, count: 64)
            while recv(WinSock.socket(fd), &sink, Int32(sink.count), 0) > 0 {}
        }

        public func close() {
            lock.lock()
            defer { lock.unlock() }
            guard !closed else { return }
            closed = true
            closesocket(WinSock.socket(fd))
        }

        deinit { close() }
    }
}

/// Where Glance keeps its files on Windows. Everything sits under
/// `%LOCALAPPDATA%\Glance`, machine-local rather than roaming: it holds the
/// control API's token and port and the boards plugged into this computer.
///
/// - `Glance\` is what `~/.config/glance` is elsewhere: config.json,
///   control.json, deck.json, presets, replies, widgets.
/// - `Glance\State\` is `~/.local/state/glance`: logs, trust records.
/// - `Glance\Cache\` is `~/.cache/glance`.
///
/// The user profile's AppData is readable only by its owner (and
/// administrators), which is what mode 0600 gives the same files elsewhere.
public enum WindowsFolders {
    /// The user's profile folder: `USERPROFILE`, else `HOME`, else the
    /// account's own. An environment made by hand (as tests make them) may
    /// name only `HOME`; it must never fall through to the real profile.
    public static func profile(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        for key in ["USERPROFILE", "HOME"] {
            if let value = environment[key], !value.isEmpty { return value }
        }
        return NSHomeDirectory()
    }

    /// `LOCALAPPDATA`, else `AppData\Local` in the profile.
    public static func localAppData(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let local = environment["LOCALAPPDATA"], !local.isEmpty { return URL(fileURLWithPath: local, isDirectory: true) }
        return URL(fileURLWithPath: profile(environment), isDirectory: true).appendingPathComponent("AppData/Local", isDirectory: true)
    }

    public static func config(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        localAppData(environment).appendingPathComponent("Glance", isDirectory: true)
    }

    public static func state(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        config(environment).appendingPathComponent("State", isDirectory: true)
    }

    public static func cache(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        config(environment).appendingPathComponent("Cache", isDirectory: true)
    }
}

/// `FIONBIO`, a macro built from `_IOW`, which Swift does not import.
public let FIONBIO_: Int32 = Int32(bitPattern: 0x8004_667E)
#endif
