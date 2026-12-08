import Foundation
import GlanceControl
import XCTest

@testable import GlanceRuntime

/// Finding the agents' own programs for the hooks panel, with stand-ins.
final class HookCLITests: XCTestCase {
    func testFindsEachAgentsProgramAndItsVersion() throws {
        let dir = temporaryDirectory("glance-hookcli")
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, line) in [("opencode", "opencode v2.4.5"), ("claude", "2.1.339 (Claude Code)")] {
            let tool = dir.appendingPathComponent(name)
            try "#!/bin/sh\necho '\(line)'\necho more\n".write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        let finder = InterpreterFinder(searchPath: [dir.path])

        let opencode = HookCLI.detect(.opencode, finder: finder)
        XCTAssertTrue(opencode.installed)
        XCTAssertEqual(opencode.path, dir.appendingPathComponent("opencode").path)
        XCTAssertEqual(opencode.version, "opencode v2.4.5", "the first line, as printed")

        let all = HookCLI.detectAll(finder: finder)
        XCTAssertEqual(Set(all.keys), Set(HookInstaller.Agent.allCases))
        XCTAssertEqual(all[.claude]?.version, "2.1.339 (Claude Code)")
        XCTAssertEqual(all[.codex], HookCLI(), "not installed")
        XCTAssertFalse(all[.codex]?.installed ?? true)
    }
}
