import Foundation
import GlanceCore

/// What Glance knows about the local OpenCode server at one moment.
public enum OpenCodeStatus: Equatable, Sendable {
    /// No registration file: OpenCode has not started its shared server.
    case notFound
    /// A registration file exists but the server did not answer.
    case unreachable(url: String, reason: String)
    case connected(url: String, version: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// One poll of everything the app shows.
public struct Snapshot: Equatable, Sendable {
    public var ports: [SerialPortInfo] = []
    public var openCode: OpenCodeStatus = .notFound
    public var sessions: [SessionInfo] = []
    public var runningSessionIDs: Set<String> = []

    public init() {}

    public var boards: [SerialPortInfo] { ports.filter(\.likelyBoard) }
    public var runningSessions: [SessionInfo] { sessions.filter { runningSessionIDs.contains($0.id) } }

    /// Gathers ports and OpenCode state. Never throws: failures become status.
    public static func capture(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        devDirectory: String = "/dev"
    ) async -> Snapshot {
        var snapshot = Snapshot()
        snapshot.ports = SerialPorts.list(devDirectory: devDirectory)

        guard let service = OpenCodeDiscovery.discover(environment: environment, home: home) else {
            return snapshot
        }
        do {
            let client = try OpenCodeClient(service: service)
            let info = try await client.info()
            snapshot.openCode = .connected(url: service.url, version: info.version)
            snapshot.sessions = try await client.sessions()
            snapshot.runningSessionIDs = try await client.activeSessionIDs()
        } catch {
            // Keep a successful connection if only a later call failed.
            if !snapshot.openCode.isConnected {
                snapshot.openCode = .unreachable(url: service.url, reason: describe(error))
            }
        }
        return snapshot
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? OpenCodeError { return error.description }
        return error.localizedDescription
    }
}

public enum Doctor {
    /// Plain-text report for `Glance --doctor`, meant to be pasted into an issue.
    public static func report(_ snapshot: Snapshot, version: String) -> String {
        var lines = ["Glance \(version) doctor", ""]

        lines.append("Serial ports (\(snapshot.ports.count)):")
        if snapshot.ports.isEmpty { lines.append("  none") }
        for port in snapshot.ports {
            lines.append("  \(port.likelyBoard ? "[board?]" : "[other] ") \(port.path)")
        }
        lines.append("")

        switch snapshot.openCode {
        case .notFound:
            lines.append("OpenCode: no registration file found (is OpenCode 2 running?)")
            for file in OpenCodeDiscovery.registrationFiles() { lines.append("  looked in \(file.path)") }
        case .unreachable(let url, let reason):
            lines.append("OpenCode: registered at \(url) but unreachable: \(reason)")
        case .connected(let url, let version):
            lines.append("OpenCode: connected to \(url) (server \(version))")
            lines.append("Sessions: \(snapshot.sessions.count) listed, \(snapshot.runningSessionIDs.count) running")
            for session in snapshot.sessions.prefix(10) {
                let state = snapshot.runningSessionIDs.contains(session.id) ? "RUN " : "idle"
                lines.append("  \(state) \(session.projectName): \(session.displayTitle)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
