import Foundation
import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import GlanceCockpit

#if os(Windows)
final class T3EndToEndTests: XCTestCase {
    func testNotOnWindows() throws {
        throw XCTSkip("starts throwaway T3 Code servers with a POSIX environment (HOME, /usr/bin); not ported to Windows")
    }
}
#else
// SOCK_STREAM is an enum on Linux and a plain number on macOS, and inside a
// test case `bind` means NSObject's Cocoa binding there.
#if canImport(Darwin)
private let streamSocket = SOCK_STREAM
#else
private let streamSocket = Int32(SOCK_STREAM.rawValue)
#endif

private func bindSocket(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
    bind(fd, address, length)
}

/// The T3 source against real T3 Code servers: two throwaway ones, each on
/// its own data folder and port, started from the `t3` command found on
/// this computer. Skipped where T3 Code is not installed.
///
/// Nothing here touches a T3 Code the user runs: the servers get an empty
/// home, and no provider is signed in there, so a started thread costs
/// nothing (it fails, which is a state worth showing).
final class T3EndToEndTests: XCTestCase {
    var root: URL!
    var servers: [Process] = []
    var command: URL!

    override func setUpWithError() throws {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        // Only to find the program: `$GLANCE_T3_CLI`, PATH, or where T3 installs it.
        guard let found = T3Discovery.command(t3Home: home.appendingPathComponent(".t3"), environment: environment, home: home) else {
            throw XCTSkip("T3 Code is not installed here (no t3 command); set GLANCE_T3_CLI to test against one")
        }
        command = found
        root = FileManager.default.temporaryDirectory.appendingPathComponent("glance-t3-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
    }

    override func tearDown() {
        // Only the processes started here, by their handles.
        for server in servers where server.isRunning { server.terminate() }
        for server in servers { server.waitUntilExit() }
        servers = []
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// An environment with nothing of the user's in it: no credentials of
    /// any agent, no T3 home.
    var bare: [String: String] {
        ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": root.appendingPathComponent("home").path, "LANG": "C.UTF-8"]
    }

    func freePort() throws -> Int {
        let fd = socket(AF_INET, streamSocket, 0)
        guard fd >= 0 else { throw XCTSkip("no socket") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bindSocket(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        guard bound else { throw XCTSkip("no free port") }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    @discardableResult
    func t3(_ arguments: [String], home: URL) throws -> JSONValue? {
        let process = Process()
        process.executableURL = command
        process.arguments = arguments + ["--base-dir", home.path]
        process.environment = bare
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw T3Error.command("t3 \(arguments.first ?? "") exited \(process.terminationStatus)") }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Starts a server on its own home and waits until it says where it is.
    func startServer(_ name: String) throws -> (home: URL, server: T3Server, port: Int) {
        let home = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("userdata"), withIntermediateDirectories: true)
        // Links between servers are a Labs feature, off by default.
        try Data(#"{"linkedEnvironmentsEnabled":true}"#.utf8).write(to: home.appendingPathComponent("userdata/settings.json"))
        let process = Process()
        process.executableURL = command
        let port = try freePort()
        process.arguments = ["serve", "--base-dir", home.path, "--host", "127.0.0.1", "--port", String(port), "--no-browser"]
        process.environment = bare
        process.currentDirectoryURL = root
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        servers.append(process)
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, process.isRunning {
            if let server = T3Discovery.server(in: home) { return (home, server, port) }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw XCTSkip("the throwaway T3 server did not start")
    }

    func testThreadsOfAServerAndOfAMachineItIsLinkedToReachTheCockpit() async throws {
        let a = try startServer("a")
        let b = try startServer("b")
        // From T3 0.1.15 `t3 serve` runs the server in a child process, and
        // the runtime file names that one: compare where it answers.
        XCTAssertEqual(a.server.origin.port, a.port, "the runtime file names the server just started")

        // A project and a thread on each; no provider is signed in, so the
        // threads fail without running anything.
        for (index, server) in [a, b].enumerated() {
            let project = root.appendingPathComponent(index == 0 ? "alpha" : "beta")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try t3(["project", "add", project.path], home: server.home)
            _ = try? t3(["thread", "start", project.path, "Say hello", "--title", index == 0 ? "First thread" : "Second thread",
                         "--provider", "codex", "--model", "gpt-5.1-codex", "--json"], home: server.home)
        }
        // Link A to B, read-only, the way a user links two of their machines.
        let pairing = try XCTUnwrap(try t3(["auth", "pairing", "create", "--ttl", "5m", "--json"], home: b.home)?["credential"]?.string)
        try t3(["environment", "link", b.server.origin.absoluteString, "--pairing-code", pairing, "--access", "read-only"], home: a.home)
        let labelB = try await T3Client.environment(at: b.server.origin).label

        // Glance: found through the T3 home, signed in by itself.
        let config = root.appendingPathComponent("config")
        var options = T3Source.Options(
            configDirectory: config, environment: ["T3CODE_HOME": a.home.path, "GLANCE_T3_CLI": command.path], home: root.appendingPathComponent("home"))
        let store = CockpitStore()
        let source = T3Source(store: store, options: options)
        await source.pollOnce()
        let status = source.status
        XCTAssertEqual(status.state, "live", status.detail ?? status.servers.first?.detail ?? "")
        XCTAssertTrue(status.installed)
        let machines = try XCTUnwrap(status.servers.first?.machines)
        XCTAssertEqual(machines.map(\.linked), [false, true])
        XCTAssertEqual(machines.last?.name, labelB)
        XCTAssertEqual(machines.map(\.status), ["reachable", "reachable"])
        XCTAssertEqual(machines.map(\.threads), [1, 1])
        XCTAssertEqual(store.state.host(T3Reducer.localHost)?.connection, .live)

        let sessions = store.state.orderedSessions
        XCTAssertEqual(Set(sessions.compactMap(\.title)), ["First thread", "Second thread"])
        let first = try XCTUnwrap(sessions.first { $0.title == "First thread" })
        let second = try XCTUnwrap(sessions.first { $0.title == "Second thread" })
        XCTAssertNil(first.machine)
        XCTAssertEqual(second.machine, labelB)
        XCTAssertEqual(first.kind, .codex)
        XCTAssertEqual(first.projectName, "alpha")
        XCTAssertEqual(second.projectName, "beta")
        XCTAssertEqual(first.via, "T3 Code")
        XCTAssertEqual(first.model?.id, "gpt-5.1-codex")
        XCTAssertEqual(first.capabilities, [])
        XCTAssertNotNil(first.transcript.first { $0.kind == .user && $0.text.contains("Say hello") }, "the thread's own text is read")
        // Without a signed-in provider the run cannot succeed.
        XCTAssertTrue([SessionStatus.failed, .running, .idle].contains(first.status), "\(first.status)")
        XCTAssertFalse(first.needsYou)

        // The sign-in is kept: a second start asks T3 for nothing new.
        let saved = config.appendingPathComponent("t3-state.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        options.pairingCode = { _, _ in throw T3Error.command("a second pairing code was asked for") }
        let again = T3Source(store: CockpitStore(), options: options)
        await again.pollOnce()
        XCTAssertEqual(again.status.state, "live", again.status.servers.first?.detail ?? "")

        // The report a user would send, and the switch.
        let lines = await T3Report.lines(options: options)
        XCTAssertEqual(lines.last, "result:      live")
        XCTAssertFalse(lines.joined().contains("First thread"))
        options.enabled = false
        let off = T3Source(store: store, options: options)
        await off.pollOnce()
        XCTAssertEqual(off.status.state, "off")

        // B stops: its threads go after the grace, A's stay.
        servers[1].terminate()
        servers[1].waitUntilExit()
        var patient = options
        patient.enabled = nil
        patient.unreachableGrace = 0
        let later = T3Source(store: store, options: patient)
        await later.pollOnce()
        try await Task.sleep(nanoseconds: 300_000_000)
        await later.pollOnce()
        XCTAssertEqual(store.state.orderedSessions.compactMap(\.title), ["First thread"])

        // A stops and takes its runtime file along: the board goes quiet.
        servers[0].terminate()
        servers[0].waitUntilExit()
        await later.pollOnce()
        XCTAssertNil(store.state.host(T3Reducer.localHost))
        XCTAssertTrue(store.state.sessions.isEmpty)
        XCTAssertEqual(later.status.state, "stopped")
    }

    func testAServerElsewhereIsReadWithAPairingCodeFromTheSettings() async throws {
        let remote = try startServer("remote")
        let project = root.appendingPathComponent("gamma")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try t3(["project", "add", project.path], home: remote.home)
        _ = try? t3(["thread", "start", project.path, "Say hello", "--title", "Far thread", "--provider", "codex", "--model", "gpt-5.1-codex", "--json"], home: remote.home)
        // What the user does on the other machine, then pastes into t3.json.
        let code = try XCTUnwrap(try t3(["auth", "pairing", "create", "--scope", "orchestration:read", "--ttl", "5m", "--json"], home: remote.home)?["credential"]?.string)

        let config = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let settings: JSONValue = ["servers": [["url": .string(remote.server.origin.absoluteString), "name": "far", "pairingCode": .string(code)]]]
        try JSONEncoder().encode(settings).write(to: T3Config.file(in: config))
        // No T3 Code on "this" computer: an empty home.
        let options = T3Source.Options(configDirectory: config, environment: [:], home: root.appendingPathComponent("home"))
        let store = CockpitStore()
        let source = T3Source(store: store, options: options)
        await source.pollOnce()
        XCTAssertEqual(source.status.state, "live", source.status.servers.first?.detail ?? "")
        XCTAssertFalse(source.status.installed)
        let session = try XCTUnwrap(store.state.orderedSessions.first)
        XCTAssertEqual(session.title, "Far thread")
        XCTAssertEqual(session.machine, "far")
        XCTAssertEqual(store.state.hosts.map(\.name), ["T3 Code (far)"])

        // A wrong code is said, not retried in a loop.
        try FileManager.default.removeItem(at: config.appendingPathComponent("t3-state.json"))
        let wrong: JSONValue = ["servers": [["url": .string(remote.server.origin.absoluteString), "pairingCode": "not-a-code"]]]
        try JSONEncoder().encode(wrong).write(to: T3Config.file(in: config))
        let refused = T3Source(store: CockpitStore(), options: options)
        await refused.pollOnce()
        XCTAssertEqual(refused.status.servers.first?.state, "signin", refused.status.servers.first?.detail ?? "")
        XCTAssertTrue(refused.status.servers.first?.detail?.contains("pairing code") == true, refused.status.servers.first?.detail ?? "")
    }
}
#endif
