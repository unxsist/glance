import Foundation

/// What Glance finds of T3 Code on this computer, as text: the answer to
/// "why does my board show no T3 threads". `glance-watch t3` prints it.
public enum T3Report {
    /// Looks, signs in if it can, reads once and describes each step.
    /// Without `threads` the lines hold machine names and counts but no
    /// thread titles, folders or sign-ins, so they can be passed on.
    public static func lines(options: T3Source.Options = T3Source.Options(), threads: Bool = false) async -> [String] {
        func short(_ url: URL) -> String {
            let path = url.path, home = options.home.path
            return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        }
        var out: [String] = []
        let loaded = T3Config.load(from: options.configDirectory)
        let config = loaded.config
        let fromEnvironment = T3Source.switchValue(options.environment["GLANCE_T3"])
        let enabled = options.enabled ?? fromEnvironment ?? config.enabled
        let why = options.enabled != nil ? "set by the program" : fromEnvironment != nil ? "$GLANCE_T3" : config.enabled ? "default" : "t3.json"
        out.append("source:      \(enabled ? "on" : "off") (\(why))")
        out.append("settings:    \(short(T3Config.file(in: options.configDirectory)))" + (loaded.problem.map { " (\($0))" } ?? ""))

        let homes = config.home.map { [URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)] }
            ?? T3Discovery.homes(environment: options.environment, home: options.home)
        var local: T3Server?
        for home in homes {
            let hasData = FileManager.default.fileExists(atPath: home.appendingPathComponent("userdata").path)
            let hasFile = FileManager.default.fileExists(atPath: T3Discovery.runtimeFile(in: home).path)
            let server = T3Discovery.server(in: home, processAlive: options.processAlive)
            local = local ?? server
            let state = server != nil ? "server running" + (server?.version.map { " (\($0))" } ?? "")
                : hasFile ? "runtime file is there, but its server is not running"
                : hasData ? "T3 Code was here, no server running" : "nothing there"
            out.append("T3 home:     \(short(home)): \(state)")
        }
        if let local {
            let explicit = config.command.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let command = explicit ?? T3Discovery.command(t3Home: local.home, environment: options.environment, home: options.home)
            out.append("t3 command:  " + (command.map(short) ?? "not found (install it in T3 Code: Settings, About, t3 command; or set GLANCE_T3_CLI)"))
        }
        let listed = config.servers.filter { $0.enabled != false }
        if !listed.isEmpty { out.append("in t3.json:  \(listed.count) server\(listed.count == 1 ? "" : "s")") }
        guard enabled else { return out }
        guard local != nil || !listed.isEmpty else {
            out.append("result:      no T3 server to read. Start T3 Code on this computer, or list a server in t3.json.")
            return out
        }

        let store = CockpitStore()
        let source = T3Source(store: store, options: options)
        await source.pollOnce()
        let status = source.status
        for server in status.servers {
            out.append("server:      \(server.name): \(server.state)" + (server.detail.map { ", \($0)" } ?? ""))
            for machine in server.machines {
                let how = machine.linked ? "linked, \(machine.status)" : "this server"
                out.append("  machine:   \(machine.name) (\(how)): \(machine.threads) shown, \(machine.running) running, \(machine.needsYou) need you")
            }
            if server.state == "live", server.machines.count <= 1 {
                out.append("  links:     none. Machines this T3 server is linked to (T3 Code: Settings, Labs, Linked environments) show here by themselves.")
            }
        }
        if threads {
            for session in store.state.orderedSessions {
                let place = [session.kind.displayName, session.machine].compactMap { $0 }.joined(separator: " @ ")
                out.append("  \(session.status.label.padding(toLength: 9, withPad: " ", startingAt: 0)) \(place): \(session.displayTitle)" + (session.waitingFor.map { " [\($0)]" } ?? ""))
            }
        }
        out.append("result:      \(status.state)" + (status.detail.map { ", \($0)" } ?? ""))
        return out
    }
}
