import Foundation

/// A running T3 Code server on this computer, as its runtime file names it.
public struct T3Server: Equatable, Sendable {
    /// Where it answers, e.g. `http://127.0.0.1:3773`.
    public var origin: URL
    public var pid: Int32
    public var version: String?
    /// The T3 home it runs on (`~/.t3` unless moved).
    public var home: URL

    public init(origin: URL, pid: Int32, version: String? = nil, home: URL) {
        self.origin = origin
        self.pid = pid
        self.version = version
        self.home = home
    }
}

/// Finds T3 Code on this computer: its data directory, its running server
/// and its command line. Nothing here talks to the server.
///
/// T3 keeps everything under one "T3 home": `$T3CODE_HOME`, else `~/.t3`
/// (the same on macOS, Linux and Windows; the desktop app uses it too). A
/// running server writes `userdata/server-runtime.json` there and removes it
/// when it stops. See `docs/t3.md`.
public enum T3Discovery {
    /// T3 homes to look in, most specific first.
    public static func homes(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var out: [URL] = []
        if let explicit = environment["T3CODE_HOME"]?.trimmingCharacters(in: .whitespaces), !explicit.isEmpty {
            out.append(URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath))
        }
        // Windows gives the profile folder in USERPROFILE; Foundation's home
        // is the same folder there.
        if let profile = environment["USERPROFILE"], !profile.isEmpty {
            out.append(URL(fileURLWithPath: profile).appendingPathComponent(".t3"))
        }
        out.append(home.appendingPathComponent(".t3"))
        var seen = Set<String>()
        return out.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// The runtime file of a T3 home.
    public static func runtimeFile(in home: URL) -> URL {
        home.appendingPathComponent("userdata/server-runtime.json")
    }

    /// True when T3 Code has ever run here (a T3 home with data exists).
    public static func isInstalled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        homes(environment: environment, home: home).contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("userdata").path)
        }
    }

    struct RuntimeState: Decodable {
        var pid: Int
        var origin: String
        var serverVersion: String?
    }

    /// Reads a runtime file. Nil when it is missing, unreadable, or names a
    /// process that is gone (a server that crashed leaves its file behind).
    public static func server(
        in home: URL, processAlive: (Int32) -> Bool = { AgentHub.isAlive($0) }
    ) -> T3Server? {
        guard let data = try? Data(contentsOf: runtimeFile(in: home)),
              let state = try? JSONDecoder().decode(RuntimeState.self, from: data),
              let origin = URL(string: state.origin), origin.scheme != nil, origin.host != nil,
              state.pid > 0, state.pid <= Int(Int32.max), processAlive(Int32(state.pid))
        else { return nil }
        return T3Server(origin: origin, pid: Int32(state.pid), version: state.serverVersion, home: home)
    }

    /// The running server of the first T3 home that has one.
    public static func discover(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        processAlive: (Int32) -> Bool = { AgentHub.isAlive($0) }
    ) -> T3Server? {
        for candidate in homes(environment: environment, home: home) {
            if let server = server(in: candidate, processAlive: processAlive) { return server }
        }
        return nil
    }

    /// Places the `t3` command can be, best first: `$GLANCE_T3_CLI`, every
    /// folder on `PATH`, `~/.local/bin` and `~/bin` (where T3's installer
    /// and its desktop app link it; a GUI app's `PATH` has neither), the
    /// launcher the desktop app keeps in its home (`~/.t3/bin`, there even
    /// when it was never linked), `/opt/homebrew/bin` and `/usr/local/bin`
    /// (older desktop apps linked it there, and Homebrew and npm put
    /// commands there; a Mac app's `PATH` has neither), then the versions
    /// T3 keeps in its home.
    public static func commandCandidates(
        t3Home: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var out: [URL] = []
        if let explicit = environment["GLANCE_T3_CLI"], !explicit.isEmpty {
            out.append(URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath))
        }
        #if os(Windows)
        // npm also leaves a shell script named `t3` there, for Git Bash;
        // Windows itself runs the .exe or the .cmd.
        let names = ["t3.exe", "t3.cmd"]
        // A drive letter has a colon; Windows separates PATH with ";" only.
        let folders = (environment["PATH"] ?? environment["Path"] ?? "").split(separator: ";")
        #else
        let names = ["t3", "t3.exe", "t3.cmd"]
        let folders = (environment["PATH"] ?? "").split(whereSeparator: { $0 == ":" || $0 == ";" })
        #endif
        for folder in folders where !folder.isEmpty {
            for name in names { out.append(URL(fileURLWithPath: String(folder)).appendingPathComponent(name)) }
        }
        for folder in [".local/bin", "bin"] {
            for name in names { out.append(home.appendingPathComponent(folder).appendingPathComponent(name)) }
        }
        // The desktop app's own launcher, `t3` (`t3.cmd` on Windows).
        for name in names { out.append(t3Home.appendingPathComponent("bin").appendingPathComponent(name)) }
        #if !os(Windows)
        for folder in ["/opt/homebrew/bin", "/usr/local/bin"] {
            for name in names { out.append(URL(fileURLWithPath: folder).appendingPathComponent(name)) }
        }
        #endif
        let versions = t3Home.appendingPathComponent("runtime/versions")
        let installed = ((try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []).sorted(by: >)
        for version in installed {
            for name in names.prefix(2) { out.append(versions.appendingPathComponent(version).appendingPathComponent(name)) }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.path).inserted }
    }

    /// The first candidate that exists and can be run.
    public static func command(
        t3Home: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        commandCandidates(t3Home: t3Home, environment: environment, home: home).first {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }
            #if os(Windows)
            // Foundation asks Windows for a program image, which a .cmd is not.
            return true
            #else
            return FileManager.default.isExecutableFile(atPath: $0.path)
            #endif
        }
    }
}
