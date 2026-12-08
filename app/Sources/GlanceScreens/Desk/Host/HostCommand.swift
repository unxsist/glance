import Foundation

/// One program to run on the host: an argument vector, never a string
/// that is re-parsed, so labels, URLs and typed text cannot turn into shell
/// syntax. Shell commands from the deck file are explicit (`/bin/sh -c`).
public struct HostCommand: Equatable, Sendable, CustomStringConvertible {
    /// A program name (searched on `HostSearchPath`) or an absolute path.
    public var executable: String
    public var arguments: [String]
    /// Working directory; nil is the user's home.
    public var directory: String?
    /// Added to (and overriding) the inherited environment.
    public var environment: [String: String]
    /// Written to the program's stdin, which is then closed.
    public var input: String?
    /// Start it and report success once it is running, without waiting for
    /// it to finish (an app, a browser). It runs in its own session, so it
    /// outlives Glance.
    public var detached: Bool

    public init(
        _ executable: String, _ arguments: [String] = [], directory: String? = nil,
        environment: [String: String] = [:], input: String? = nil, detached: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
        self.input = input
        self.detached = detached
    }

    /// `/bin/sh -c <script>`.
    public static func shell(_ script: String, directory: String? = nil, environment: [String: String] = [:]) -> HostCommand {
        HostCommand("/bin/sh", ["-c", script], directory: directory, environment: environment)
    }

    /// For logs and the confirmation sheet: what a person would type.
    public var description: String {
        if executable == "/bin/sh", arguments.count == 2, arguments[0] == "-c" { return arguments[1] }
        return ([executable] + arguments).map(HostCommand.quoted).joined(separator: " ")
    }

    static func quoted(_ word: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@%+=:,./-_"))
        if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// How a host command ended.
public struct HostResult: Equatable, Sendable {
    /// Exit status, or nil when it did not exit normally (killed, never started).
    public var status: Int32?
    /// stdout, capped (see `HostProcess.outputLimit`).
    public var output: String
    /// stderr, capped.
    public var error: String
    public var timedOut: Bool
    /// Set when the program could not be started at all.
    public var launchError: String?

    public init(status: Int32?, output: String = "", error: String = "", timedOut: Bool = false, launchError: String? = nil) {
        self.status = status
        self.output = output
        self.error = error
        self.timedOut = timedOut
        self.launchError = launchError
    }

    public var succeeded: Bool { status == 0 && !timedOut && launchError == nil }

    /// A few words for a key cap or a banner: `EXIT 2`, `TIMED OUT`,
    /// `NOT FOUND: wpctl`, followed by the last line of stderr when there is one.
    public var failureReason: String {
        if let launchError { return launchError }
        if timedOut { return "timed out" }
        let last = (error.isEmpty ? output : error)
            .split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let head: String
        switch status {
        case .some(127): head = "command not found"
        case .some(let code): head = "exit \(code)"
        case .none: head = "killed"
        }
        return last.isEmpty || status == 127 ? head : "\(head): \(last)"
    }
}

/// Runs host commands. The real one is `HostProcess`; tests inject a fake.
public protocol HostRunner: Sendable {
    func run(_ command: HostCommand, timeout: TimeInterval) async -> HostResult
}

/// Where programs are looked up. GUI apps on macOS start with a minimal
/// PATH, so the usual install locations are searched too (as for widgets).
public enum HostSearchPath {
    public static func directories(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        var dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += [
            "\(home)/.local/bin", "\(home)/.local/share/mise/shims", "\(home)/.bun/bin", "/opt/homebrew/bin",
            "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public static var variable: String { directories().joined(separator: ":") }

    /// The full path of `program`, or nil. Paths with a slash are taken as given.
    public static func find(_ program: String, in dirs: [String] = directories()) -> String? {
        if program.contains("/") { return FileManager.default.isExecutableFile(atPath: program) ? program : nil }
        for dir in dirs {
            let path = (dir as NSString).appendingPathComponent(program)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}
