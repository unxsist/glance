import Foundation
import XCTest

@testable import GlanceControl

/// `glancectl hooks install|uninstall` on fixture files: the exact change,
/// idempotent, and nothing else touched.
final class AgentInstallerTests: XCTestCase {
    var dir: URL!
    let exe = "/Applications/Glance.app/Contents/MacOS/glancectl"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("glance-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    func file(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    @discardableResult
    func run(_ installer: HookInstaller, remove: Bool = false) throws -> [HookInstaller.Change] {
        let changes = try installer.plan(remove: remove).filter(\.changed)
        try HookInstaller.apply(changes)
        return changes
    }

    // MARK: Claude Code

    static let claudeSettings = """
        {
          "model": "opus",
          "permissions": {
            "allow": [
              "Bash(npm test:*)"
            ]
          },
          "hooks": {
            "Stop": [
              {
                "matcher": "",
                "hooks": [
                  {
                    "type": "command",
                    "command": "say done"
                  }
                ]
              }
            ]
          },
          "statusLine": {
            "type": "command",
            "command": "~/.claude/statusline.sh"
          }
        }

        """

    func testClaudeInstallAddsOnlyOurHooksAndIsIdempotent() throws {
        let path = file("settings.json")
        try Self.claudeSettings.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let installer = HookInstaller(agent: .claude, executable: exe, target: path)

        let changes = try run(installer)
        XCTAssertEqual(changes.count, 1)
        let after = try XCTUnwrap(read(path))
        let json = try OrderedJSON.parse(after)
        // Everything else is as it was, in the same order.
        XCTAssertEqual(json["model"]?.string, "opus")
        XCTAssertEqual(json["permissions"], try OrderedJSON.parse(Self.claudeSettings)["permissions"])
        XCTAssertEqual(json["statusLine"], try OrderedJSON.parse(Self.claudeSettings)["statusLine"])
        if case .object(let pairs) = json { XCTAssertEqual(pairs.map(\.0), ["model", "permissions", "hooks", "statusLine"]) }
        // Their Stop hook stays first; ours is its own group after it.
        let stop = try XCTUnwrap(json["hooks"]?["Stop"]?.array)
        XCTAssertEqual(stop.count, 2)
        XCTAssertEqual(stop[0]["hooks"]?.array?.first?["command"]?.string, "say done")
        XCTAssertEqual(stop[1]["hooks"]?.array?.first?["command"]?.string, exe)
        XCTAssertEqual(stop[1]["hooks"]?.array?.first?["args"], .array([.string("hook"), .string("claude")]))
        XCTAssertEqual(stop[1]["hooks"]?.array?.first?["async"], .bool(true), "reporting never holds the agent up")
        // Permission requests wait (synchronous, longer than the board window).
        let permission = try XCTUnwrap(json["hooks"]?["PermissionRequest"]?.array?.first?["hooks"]?.array?.first)
        XCTAssertNil(permission["async"])
        XCTAssertEqual(permission["timeout"], .number("660"))
        let end = try XCTUnwrap(json["hooks"]?["SessionEnd"]?.array?.first?["hooks"]?.array?.first)
        XCTAssertEqual(end["timeout"], .number("2"))
        // File mode and a backup.
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertEqual(read(path + ".glance-backup"), Self.claudeSettings)
        XCTAssertTrue(installer.isInstalled())

        // Again: nothing to do, byte for byte.
        XCTAssertTrue(try run(installer).isEmpty)
        XCTAssertEqual(read(path), after)

        // A new location for glancectl replaces ours instead of adding more.
        let moved = HookInstaller(agent: .claude, executable: "/usr/local/bin/glancectl", target: path)
        try run(moved)
        let movedJSON = try OrderedJSON.parse(XCTUnwrap(read(path)))
        XCTAssertEqual(movedJSON["hooks"]?["Stop"]?.array?.count, 2)
        XCTAssertEqual(movedJSON["hooks"]?["Stop"]?.array?.last?["hooks"]?.array?.first?["command"]?.string, "/usr/local/bin/glancectl")

        // Uninstall: back to the original content.
        try run(moved, remove: true)
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(path))), try OrderedJSON.parse(Self.claudeSettings))
        XCTAssertFalse(moved.isInstalled())
        XCTAssertTrue(try run(moved, remove: true).isEmpty, "uninstall twice: nothing to do")
    }

    func testClaudeInstallIntoAMissingFileAndRemoveLeavesNoHooksKey() throws {
        let path = file("new/settings.json")
        let installer = HookInstaller(agent: .claude, executable: exe, target: path)
        XCTAssertTrue(try installer.plan(remove: true).filter(\.changed).isEmpty, "nothing to remove from nothing")
        try run(installer)
        XCTAssertTrue(installer.isInstalled())
        try run(installer, remove: true)
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(path))), .object([]))
    }

    func testClaudeInstallRefusesFilesItCannotUnderstand() throws {
        let path = file("settings.json")
        for bad in ["{ not json", "[1, 2]", #"{"hooks": []}"#] {
            try bad.write(toFile: path, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try HookInstaller(agent: .claude, executable: exe, target: path).plan(), bad)
            XCTAssertEqual(read(path), bad, "left alone")
        }
    }

    // MARK: Codex

    static let codexConfig = """
        model = "gpt-6-sol"

        [projects."/Users/sam/code/app"]
        trust_level = "trusted"

        """

    static let codexHooks = """
        {
          "hooks": {
            "PreToolUse": [
              {
                "matcher": "Bash",
                "hooks": [
                  {
                    "type": "command",
                    "command": "~/bin/audit.sh"
                  }
                ]
              }
            ]
          }
        }

        """

    func testCodexInstallAddsHooksAndTrustAndUninstallRestores() throws {
        let home = dir.appendingPathComponent("codex").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let config = home + "/config.toml", hooks = home + "/hooks.json"
        try Self.codexConfig.write(toFile: config, atomically: true, encoding: .utf8)
        try Self.codexHooks.write(toFile: hooks, atomically: true, encoding: .utf8)
        let installer = HookInstaller(agent: .codex, executable: exe, target: home)

        let changes = try run(installer)
        XCTAssertEqual(Set(changes.map(\.path)), [config, hooks])
        let json = try OrderedJSON.parse(XCTUnwrap(read(hooks)))
        let pre = try XCTUnwrap(json["hooks"]?["PreToolUse"]?.array)
        XCTAssertEqual(pre.count, 2, "their audit hook stays")
        XCTAssertEqual(pre[0]["hooks"]?.array?.first?["command"]?.string, "~/bin/audit.sh")
        XCTAssertEqual(pre[1]["hooks"]?.array?.first?["command"]?.string, "\(exe) hook codex")
        XCTAssertEqual(HookInstaller.shellQuote("/Users/Sam Smith/bin/glancectl"), "'/Users/Sam Smith/bin/glancectl'", "run through a shell")
        XCTAssertEqual(HookInstaller.shellQuote("/x/it's"), "'/x/it'\\''s'")
        let permission = try XCTUnwrap(json["hooks"]?["PermissionRequest"]?.array?.first?["hooks"]?.array?.first)
        XCTAssertEqual(permission["timeout"], .number("30"))
        XCTAssertNil(permission["async"])

        // One trust entry per handler, at its exact position, with the hash
        // Codex computes; the user's config otherwise untouched.
        let toml = try XCTUnwrap(read(config))
        XCTAssertTrue(toml.hasPrefix(Self.codexConfig))
        let key = "\(hooks):pre_tool_use:1:0"
        let handler = try XCTUnwrap(pre[1]["hooks"]?.array?.first)
        let hash = HookInstaller.codexTrustHash(eventKey: "pre_tool_use", handler: handler)
        XCTAssertTrue(toml.contains("[hooks.state.\"\(key)\"]\ntrusted_hash = \"\(hash)\"\n"), toml)
        XCTAssertEqual(toml.components(separatedBy: "trusted_hash").count - 1, 10)
        XCTAssertFalse(toml.contains(":pre_tool_use:0:0"), "their hook is not trusted by us")

        XCTAssertTrue(try run(installer).isEmpty, "idempotent")

        try run(installer, remove: true)
        XCTAssertEqual(read(config), Self.codexConfig, "config.toml exactly as before")
        XCTAssertEqual(try OrderedJSON.parse(XCTUnwrap(read(hooks))), try OrderedJSON.parse(Self.codexHooks))
    }

    func testCodexConfigWithWindowsLineEndingsComesBackAsItWas() throws {
        let home = dir.appendingPathComponent("codex-crlf").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let config = home + "/config.toml", hooks = home + "/hooks.json"
        let crlf = Self.codexConfig.replacingOccurrences(of: "\n", with: "\r\n")
        try crlf.write(toFile: config, atomically: true, encoding: .utf8)
        try Self.codexHooks.write(toFile: hooks, atomically: true, encoding: .utf8)
        let installer = HookInstaller(agent: .codex, executable: exe, target: home)
        try run(installer)
        XCTAssertTrue(try XCTUnwrap(read(config)).hasPrefix(crlf))
        try run(installer, remove: true)
        XCTAssertEqual(read(config), crlf, "config.toml exactly as before, \\r\\n and all")
        XCTAssertTrue(HookInstaller.hasInlineHookState("model = \"x\"\r\n[hooks]\r\nstate = {}\r\n"))
    }

    func testCodexNoTrustAndInlineStateConflict() throws {
        let home = dir.appendingPathComponent("codex").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        var installer = HookInstaller(agent: .codex, executable: exe, target: home)
        installer.trust = false
        try run(installer)
        XCTAssertNil(read(home + "/config.toml"), "--no-trust leaves config.toml alone")
        XCTAssertTrue(installer.isInstalled())

        installer.trust = true
        for inline in [
            #"hooks = { state = { "x:stop:0:0" = { trusted_hash = "sha256:00" } } }"#,
            "[hooks]\nstate = {}\n",
            #"hooks.state."x:stop:0:0".trusted_hash = "sha256:00""#,
        ] {
            try inline.write(toFile: home + "/config.toml", atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try installer.plan(), "inline hooks state is not ours to rewrite: \(inline)")
        }
        // A [hooks.state."..."] table of someone else's is fine.
        try "[hooks.state.\"/x/hooks.json:stop:0:0\"]\ntrusted_hash = \"sha256:00\"\n".write(toFile: home + "/config.toml", atomically: true, encoding: .utf8)
        XCTAssertNoThrow(try installer.plan())
    }

    // MARK: Building blocks

    func testCodexTrustHashMatchesCodex() throws {
        // Codex's own fingerprint test vector (config/src/fingerprint_tests.rs):
        // sorted, compact JSON, SHA-256.
        let value = try OrderedJSON.parse(#"{"rows": [{"z": 2, "a": 1}, {"z": 4, "a": 3}], "nested": {"z": "text", "a": true}}"#)
        XCTAssertEqual(value.canonical(), #"{"nested":{"a":true,"z":"text"},"rows":[{"a":1,"z":2},{"a":3,"z":4}]}"#)
        XCTAssertEqual("sha256:" + SHA256.hex(value.canonical()), "sha256:a5e4c8fbdbc75d185b0f2b5291bfb2de10e8c523d6c89248876fd78a97c83176")

        // The identity Codex hashes: defaults filled in, no matcher.
        let handler = OrderedJSON.object([("type", .string("command")), ("command", .string("glancectl hook codex")), ("async", .bool(true))])
        let expected = OrderedJSON.object([
            ("event_name", .string("stop")),
            ("hooks", .array([.object([("async", .bool(true)), ("command", .string("glancectl hook codex")), ("timeout", .number("600")), ("type", .string("command"))])])),
        ])
        XCTAssertEqual(HookInstaller.codexTrustHash(eventKey: "stop", handler: handler), "sha256:" + SHA256.hex(expected.canonical()))
        let end = OrderedJSON.object([("type", .string("command")), ("command", .string("x"))])
        XCTAssertTrue(OrderedJSON.object([("event_name", .string("session_end")), ("hooks", .array([.object([("async", .bool(false)), ("command", .string("x")), ("timeout", .number("1")), ("type", .string("command"))])]))]).canonical()
            .contains(#""timeout":1"#))
        XCTAssertEqual(HookInstaller.codexTrustHash(eventKey: "session_end", handler: end),
                       "sha256:" + SHA256.hex(#"{"event_name":"session_end","hooks":[{"async":false,"command":"x","timeout":1,"type":"command"}]}"#))
    }

    // MARK: OpenCode

    func testOpenCodeInstallWritesOnePluginFileAndRemoveDeletesIt() throws {
        let config = dir.appendingPathComponent("opencode").path
        let plugins = config + "/plugins"
        try FileManager.default.createDirectory(atPath: plugins, withIntermediateDirectories: true)
        // The user's own configuration and plugin: never read into, never changed.
        let settings = "{\n  // mine\n  \"model\": \"anthropic/claude-sonnet\",\n  \"plugin\": [\"some-plugin\"]\n}\n"
        let theirs = "export default { id: \"mine\", setup() {} }\n"
        try settings.write(toFile: config + "/opencode.jsonc", atomically: true, encoding: .utf8)
        try theirs.write(toFile: plugins + "/mine.js", atomically: true, encoding: .utf8)
        let installer = HookInstaller(agent: .opencode, executable: exe, target: config)
        XCTAssertEqual(installer.place, plugins + "/glance.js")
        XCTAssertFalse(installer.isInstalled())

        let changes = try run(installer)
        XCTAssertEqual(changes.map(\.path), [plugins + "/glance.js"])
        XCTAssertNil(changes[0].before)
        XCTAssertTrue(installer.isInstalled())
        let source = try XCTUnwrap(read(plugins + "/glance.js"))
        XCTAssertEqual(source, OpenCodePlugin.source(executable: exe))
        XCTAssertTrue(source.hasPrefix("// Glance for OpenCode"), "says what it is, flush left")
        XCTAssertTrue(source.contains("const GLANCECTL = \"\(exe)\"\n"), "the absolute path, started without a shell")
        XCTAssertTrue(source.contains("export default {"))
        XCTAssertFalse(source.contains("__"), "every placeholder filled in")
        for event in ["session.created", "permission.asked", "form.created", "session.usage.updated"] {
            XCTAssertTrue(source.contains("\"\(event)\""), event)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: plugins).sorted(), ["glance.js", "mine.js"], "no backup of a file that is only ours")
        XCTAssertEqual(read(config + "/opencode.jsonc"), settings)
        XCTAssertEqual(read(plugins + "/mine.js"), theirs)

        XCTAssertTrue(try run(installer).isEmpty, "idempotent")

        // The app moved: the next install points the plugin at the new place.
        let moved = HookInstaller(agent: .opencode, executable: "/opt/Glance \"beta\"/glancectl", target: config)
        XCTAssertTrue(moved.isInstalled(), "still ours")
        XCTAssertEqual(try run(moved).count, 1)
        XCTAssertTrue(try XCTUnwrap(read(plugins + "/glance.js")).contains(#"const GLANCECTL = "/opt/Glance \"beta\"/glancectl""#), "quoted as a JS string")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: plugins).sorted(), ["glance.js", "mine.js"])

        let removal = try run(installer, remove: true)
        XCTAssertEqual(removal.map(\.path), [plugins + "/glance.js"])
        XCTAssertTrue(removal[0].delete)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plugins + "/glance.js"))
        XCTAssertFalse(installer.isInstalled())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: plugins), ["mine.js"])
        XCTAssertEqual(read(config + "/opencode.jsonc"), settings)
        XCTAssertTrue(try run(installer, remove: true).isEmpty, "nothing left to remove")
    }

    func testOpenCodeInstallCreatesTheFolderAndPlansNothingBeforeApply() throws {
        let config = dir.appendingPathComponent("fresh/opencode").path
        let installer = HookInstaller(agent: .opencode, executable: exe, target: config)
        let changes = try installer.plan()
        XCTAssertFalse(FileManager.default.fileExists(atPath: config), "planning writes nothing")
        XCTAssertTrue(try installer.plan(remove: true).filter(\.changed).isEmpty)

        try HookInstaller.apply(changes)
        XCTAssertTrue(installer.isInstalled())
        #if !os(Windows)  // no POSIX modes there
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: config + "/plugins/glance.js")[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o644, "a plugin anyone may read, like the ones next to it")
        #endif
    }

    func testOpenCodeNeverTouchesAGlanceJSItDidNotWrite() throws {
        let config = dir.appendingPathComponent("opencode").path
        let path = config + "/plugins/glance.js"
        try FileManager.default.createDirectory(atPath: config + "/plugins", withIntermediateDirectories: true)
        let theirs = "// my own plugin that happens to be called glance\nexport default { id: \"glance\", setup() {} }\n"
        try theirs.write(toFile: path, atomically: true, encoding: .utf8)
        let installer = HookInstaller(agent: .opencode, executable: exe, target: config)

        XCTAssertFalse(installer.isInstalled())
        XCTAssertThrowsError(try installer.plan()) { error in
            XCTAssertTrue("\(error)".contains("not written by Glance"), "\(error)")
        }
        XCTAssertTrue(try run(installer, remove: true).isEmpty)
        XCTAssertEqual(read(path), theirs)

        // The marker counts only in the comment block at the top.
        XCTAssertFalse(OpenCodePlugin.isOurs("const s = \"glancectl hooks install opencode\"\n"))
        XCTAssertFalse(OpenCodePlugin.isOurs(String(repeating: "\n", count: 20) + "// glancectl hooks install opencode\n"))
        XCTAssertTrue(OpenCodePlugin.isOurs(OpenCodePlugin.source(executable: "/x/glancectl")))
    }

    /// The plugin is JavaScript inside a Swift string: let a JavaScript
    /// engine read it, where one is installed.
    func testOpenCodePluginIsJavaScriptThatParses() throws {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/node" }
        guard let node = path.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw XCTSkip("no node on PATH") }
        let source = file("glance.mjs")
        try OpenCodePlugin.source(executable: "/opt/Glance \"beta\"/it's/glancectl").write(toFile: source, atomically: true, encoding: .utf8)
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = ["--check", source]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        process.waitUntilExit()
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, said)
    }

    func testOpenCodeConfigFolderFollowsOpenCodesOwnRules() {
        #if os(Windows)
        // OpenCode's `~` is the profile folder there.
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "/") }
        let home = ["USERPROFILE": "C:\\Users\\dev"]
        XCTAssertEqual(plain(HookInstaller.defaultTarget(.opencode, environment: home)), "C:/Users/dev/.config/opencode")
        XCTAssertEqual(plain(HookInstaller.defaultTarget(.opencode, environment: home.merging(["XDG_CONFIG_HOME": "C:\\cfg"]) { $1 })), "C:/cfg/opencode")
        XCTAssertEqual(plain(HookInstaller.defaultTarget(.opencode, environment: home.merging(["XDG_CONFIG_HOME": "C:\\cfg", "OPENCODE_CONFIG_DIR": "C:\\oc"]) { $1 })), "C:/oc")
        XCTAssertEqual(plain(HookInstaller.defaultTarget(.opencode, environment: home.merging(["XDG_CONFIG_HOME": "", "OPENCODE_CONFIG_DIR": ""]) { $1 })), "C:/Users/dev/.config/opencode")
        XCTAssertEqual(plain(HookInstaller(agent: .opencode, executable: exe, environment: home).place), "C:/Users/dev/.config/opencode/plugins/glance.js")
        // An environment without USERPROFILE (one made by hand) never means
        // the real profile.
        XCTAssertEqual(plain(HookInstaller.defaultTarget(.opencode, environment: ["HOME": "C:\\h"])), "C:/h/.config/opencode")
        XCTAssertEqual(plain(HookInstaller.defaultTarget(.claude, environment: ["HOME": "C:\\h"])), "C:/h/.claude/settings.json")
        XCTAssertEqual(plain(HookInstaller.defaultTarget(.codex, environment: ["HOME": "C:\\h"])), "C:/h/.codex")
        #else
        let home = ["HOME": "/home/dev"]
        XCTAssertEqual(HookInstaller.defaultTarget(.opencode, environment: home), "/home/dev/.config/opencode")
        XCTAssertEqual(HookInstaller.defaultTarget(.opencode, environment: home.merging(["XDG_CONFIG_HOME": "/cfg"]) { $1 }), "/cfg/opencode")
        XCTAssertEqual(HookInstaller.defaultTarget(.opencode, environment: home.merging(["XDG_CONFIG_HOME": "/cfg", "OPENCODE_CONFIG_DIR": "/oc"]) { $1 }), "/oc")
        XCTAssertEqual(HookInstaller.defaultTarget(.opencode, environment: home.merging(["XDG_CONFIG_HOME": "", "OPENCODE_CONFIG_DIR": ""]) { $1 }), "/home/dev/.config/opencode")
        XCTAssertEqual(HookInstaller(agent: .opencode, executable: exe, environment: home).place, "/home/dev/.config/opencode/plugins/glance.js")
        #endif
        XCTAssertEqual(HookInstaller.Agent.opencode.displayName, "OpenCode")
        XCTAssertEqual(HookInstaller.Agent.allCases, [.claude, .codex, .opencode])
    }

    func testSHA256KnownAnswers() {
        XCTAssertEqual(SHA256.hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(SHA256.hex(String(repeating: "a", count: 1000)),
                       "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    func testOrderedJSONKeepsOrderAndFormatsLikeTheAgents() throws {
        let text = #"{"b": 1, "a": [true, null, "x\"y", 1.5e3, {}], "c": {"z": [], "y": -0.25}}"#
        let json = try OrderedJSON.parse(text)
        if case .object(let pairs) = json { XCTAssertEqual(pairs.map(\.0), ["b", "a", "c"]) }
        XCTAssertEqual(json.pretty(), """
            {
              "b": 1,
              "a": [
                true,
                null,
                "x\\"y",
                1.5e3,
                {}
              ],
              "c": {
                "z": [],
                "y": -0.25
              }
            }
            """)
        XCTAssertEqual(try OrderedJSON.parse(json.pretty()), json)
        XCTAssertEqual(try OrderedJSON.parse("1"), try OrderedJSON.parse("1.0"), "numbers compare by value")
        for bad in ["", "{", #"{"a" 1}"#, "[1,]", "tru", #""\x""#, "{} {}"] {
            XCTAssertThrowsError(try OrderedJSON.parse(bad), bad)
        }
    }

    func testDiffShowsOnlyTheChangeWithContext() {
        let diff = HookInstaller.diff("a\nb\nc\nd\ne\nf\n", "a\nb\nc\nX\nd\ne\nf\n")
        XCTAssertTrue(diff.contains("+ X"), diff)
        XCTAssertTrue(diff.contains("  c"), diff)
        XCTAssertFalse(diff.contains("  a"), "only two lines of context")
        XCTAssertTrue(HookInstaller.diff(nil, "new\n").contains("+ new"))
    }
}
