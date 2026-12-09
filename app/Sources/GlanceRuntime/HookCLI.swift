import Foundation
import GlanceControl

/// The command-line program of an agent Glance can install hooks for
/// (`claude`, `codex`, `opencode`): where it is on this computer and the
/// version it reports.
public struct HookCLI: Equatable, Sendable {
    public var path: String?
    /// The first line of `--version`, as the program prints it.
    public var version: String?
    public var installed: Bool { path != nil }

    public init(path: String? = nil, version: String? = nil) {
        self.path = path
        self.version = version
    }

    /// Looks where widgets look for tools (so a GUI app finds it too) and
    /// asks it for its version.
    public static func detect(_ agent: HookInstaller.Agent, finder: InterpreterFinder = InterpreterFinder()) -> HookCLI {
        guard let url = finder.find(agent.rawValue) else { return HookCLI() }
        let version = MakeProcess.output(url, ["--version"], timeout: 5)?
            .split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
        return HookCLI(path: url.path, version: version)
    }

    /// Every agent hooks can be installed for.
    public static func detectAll(finder: InterpreterFinder = InterpreterFinder()) -> [HookInstaller.Agent: HookCLI] {
        var found: [HookInstaller.Agent: HookCLI] = [:]
        for agent in HookInstaller.Agent.allCases { found[agent] = detect(agent, finder: finder) }
        return found
    }
}
