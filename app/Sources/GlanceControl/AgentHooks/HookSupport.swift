import Foundation
import GlanceCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Small helpers shared by the hook adapters: trimming payloads, finding
/// the agent's process, reading transcript tails.
public enum HookSupport {
    /// A copy of `value` with long strings cut to `limit` characters and big
    /// arrays to `items`, so a hook never ships a whole file to the engine.
    public static func trimmed(_ value: JSONValue, limit: Int = 600, items: Int = 40, depth: Int = 0) -> JSONValue {
        guard depth < 8 else { return .string("…") }
        switch value {
        case .string(let s):
            return s.count > limit ? .string(String(s.prefix(limit)) + "…") : value
        case .array(let a):
            return .array(a.prefix(items).map { trimmed($0, limit: limit, items: items, depth: depth + 1) })
        case .object(let o):
            var out: [String: JSONValue] = [:]
            for (k, v) in o { out[k] = trimmed(v, limit: limit, items: items, depth: depth + 1) }
            return .object(out)
        default:
            return value
        }
    }

    /// This computer's short host name. From `gethostname`, not
    /// `ProcessInfo.hostName`, which on macOS resolves the name through DNS
    /// and can take longer than a hook may (15 s on the CI runner).
    public static var machine: String {
        #if os(Windows)
        guard let name = Win32.hostName() else { return "localhost" }
        return name.split(separator: ".").first.map(String.init) ?? name
        #else
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return "localhost" }
        let name = String(cString: buffer)
        return name.split(separator: ".").first.map(String.init) ?? name
        #endif
    }

    /// The T3 Code thread the agent runs in, which T3 puts in its
    /// environment. Glance also reads T3's threads itself; with this the
    /// two reports of one thread become one session (`docs/t3.md`).
    public static func t3Thread(_ environment: [String: String]) -> JSONValue? {
        guard let thread = environment["T3CODE_THREAD_ID"], !thread.isEmpty, thread.count <= 400 else { return nil }
        return .string(thread)
    }

    // MARK: Processes

    /// Name and parent of a process, or nil if it does not exist.
    public static func processInfo(_ pid: Int32) -> (name: String, parent: Int32)? {
        guard pid > 0 else { return nil }
        #if os(Linux)
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let open = stat.firstIndex(of: "("), let close = stat.lastIndex(of: ")") else { return nil }
        let name = String(stat[stat.index(after: open)..<close])
        let rest = stat[stat.index(after: close)...].split(separator: " ")
        guard rest.count > 2, let parent = Int32(rest[1]) else { return nil }
        // The full executable name: comm is cut to 15 characters.
        let exe = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")).map { ($0 as NSString).lastPathComponent }
        return (exe ?? name, parent)
        #elseif canImport(Darwin)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        return (name, info.kp_eproc.e_ppid)
        #elseif os(Windows)
        return Win32.processEntry(pid)
        #else
        return nil
        #endif
    }

    /// The nearest ancestor of this process whose name starts with one of
    /// `names` (e.g. the `codex` that ran this hook through a shell).
    public static func ancestor(named names: [String], maxDepth: Int = 8) -> Int32? {
        #if os(Windows)
        guard var pid = Win32.processEntry(Win32.currentProcess)?.parent else { return nil }
        #else
        var pid = getppid()
        #endif
        for _ in 0..<maxDepth {
            guard pid > 1, let info = processInfo(pid) else { return nil }
            let lower = info.name.lowercased()
            if names.contains(where: { lower.hasPrefix($0) }) { return pid }
            pid = info.parent
        }
        return nil
    }

    // MARK: Files

    /// The last `bytes` of a file as complete lines (the first, partial
    /// line is dropped when the read started mid-file).
    public static func tailLines(_ path: String, bytes: Int) -> [Substring] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }
}
