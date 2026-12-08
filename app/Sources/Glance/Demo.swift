import Foundation
import GlanceControl
import GlanceCore
import GlanceRuntime
import GlanceScreens

/// Copies the bundled example widgets (`widgets/examples`) into a widget
/// folder. The examples import `../glance.ts`; in the user's folder the
/// helper sits next to them instead, so the import is rewritten.
enum WidgetExamples {
    struct Result {
        var installed: [String] = []
        var skipped: [String] = []
    }

    static func install(to folder: URL, overwrite: Bool = false) throws -> Result {
        guard let examples = AppPaths.widgetExamples else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var result = Result()
        if let helper = AppPaths.widgetHelper {
            let target = folder.appendingPathComponent("glance.ts")
            if overwrite || !fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
                try fm.copyItem(at: helper, to: target)
            }
        }
        for name in try fm.contentsOfDirectory(atPath: examples.path).sorted() {
            let source = examples.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &isDir), !isDir.boolValue, !name.hasPrefix(".") else { continue }
            let target = folder.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path), !overwrite {
                result.skipped.append(name)
                continue
            }
            var text = try String(contentsOf: source, encoding: .utf8)
            text = text.replacingOccurrences(of: "\"../glance.ts\"", with: "\"./glance.ts\"")
            try? fm.removeItem(at: target)
            try text.write(to: target, atomically: true, encoding: .utf8)
            let mode = (try? fm.attributesOfItem(atPath: source.path)[.posixPermissions]) as? NSNumber
            if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path) }
            result.installed.append(name)
        }
        return result
    }
}

#if canImport(AppKit) && canImport(SwiftUI)
/// `--demo`: what a new user would see after a week, without hardware or
/// agents. Sample agents (OpenCode, Claude Code, Codex), three virtual
/// boards arranged as a wall, a fourth board on Wi-Fi (a stand-in speaking
/// the real protocol over loopback), a deck file being edited, a page made
/// earlier and one waiting for approval, and the example widgets.
/// Everything lives in a throwaway folder; nothing under the user's
/// config, `~/.claude` or `~/.codex` is read or written.
extension AppPaths {
    /// A path as the studio shows it: the home folder as `~`, and in the
    /// demo the throwaway folder as the config folder it stands in for.
    static func shown(_ path: String) -> String {
        var path = path
        if let dir = Demo.dir?.path {
            for prefix in ["/private" + dir, dir] where path.hasPrefix(prefix) {
                path = "~/.config/glance" + path.dropFirst(prefix.count)
                break
            }
        }
        return path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

enum Demo {
    static var dir: URL?
    static var standIn: WirelessStandIn?
    static let wifiUID: [UInt8] = [0x24, 0x0a, 0xc4, 0x5e, 0x77, 0x31]
    /// The demo's Wi-Fi board talks over loopback; show it as a board on a home network would be.
    static func shownAddress(_ address: String) -> String { dir != nil && address == "127.0.0.1" ? "192.168.1.47" : address }
    static let makePrompt = "how long this Mac has been up, its load, and how full the disk is"
    static let madePrompt = "a calm clock with the week number"

    static func widgetFolder(in dir: URL) -> URL {
        let folder = dir.appendingPathComponent("widgets")
        _ = try? WidgetExamples.install(to: folder)
        // These two need a git checkout and a GitHub sign-in, which the demo has not.
        for name in ["git-status.ts", "github-actions.ts"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        return folder
    }

    /// Engine options and shared services, before the engine starts.
    static func configure(_ o: inout GlanceEngine.Options, launch: LaunchOptions) {
        guard let config = o.configURL else { return }
        let dir = config.deletingLastPathComponent()
        Demo.dir = dir
        // Wi-Fi on a free port, local only, with the stand-in board paired
        // (both sides' keys written now, before the engine reads its own).
        if !FileManager.default.fileExists(atPath: config.path), let port = WirelessStandIn.freePort() {
            let json = #"{"version": 1, "wireless": {"enabled": true, "port": \#(port), "bind": "127.0.0.1"}}"#
            try? Data(json.utf8).write(to: config)
            standIn = try? WirelessStandIn(uid: wifiUID, ssid: "Studio 2.4G", dir: dir.appendingPathComponent("wifi"),
                                           keysFile: dir.appendingPathComponent("wireless-keys.json"), port: port, targets: ["127.0.0.1"])
        }
        // The deck: a file of the user's own with a key not yet approved.
        let deck = dir.appendingPathComponent("deck.json")
        if !FileManager.default.fileExists(atPath: deck.path) { try? DeckFileEditor.write(deckJSON, to: deck) }
        let approvals = DeckApprovals(file: dir.appendingPathComponent("deck-approved.json"))
        if let doc = try? DeckParser.parse(Data(deckJSON.utf8)) {
            // Everything but the "Tests" key was approved on a board earlier.
            for key in doc.pages.flatMap(\.keys).compactMap({ $0 }) where key.label != "Tests" { approvals.approve(key) }
        }
        let runner = HostProcess()
        DeskServices.shared = DeskServices(platform: currentDeskPlatform(), runner: runner, nowPlaying: NowPlayingMonitor.platform(runner: runner),
                                           deckFile: deck, approvals: approvals)
        // Making pages with a scripted agent: the check, pictures and approval are real.
        // Outside the config's folder: the check hides that folder from drafts.
        o.makeStateDirectory = dir.deletingLastPathComponent().appendingPathComponent(dir.lastPathComponent + "-make")
        o.makeDriver = ScriptedMakeDriver(scripts: [
            .init(keyword: "disk", fileName: "widget.sh", source: thisMacWidget,
                  manifest: #"{"feasible": true, "name": "this-mac", "title": "This Mac", "summary": "Uptime, load and how full the start-up disk is, every minute.", "data": "uptime and df"}"#),
            .init(keyword: "week number", fileName: "widget.sh", source: weekWidget,
                  manifest: #"{"feasible": true, "name": "week", "title": "Week", "summary": "The time, the day and the ISO week number.", "data": "date"}"#),
        ], pace: 0.9, costUSD: 0.021)
        o.makeAgents = demoAgents
        // Hooks go into fixture files, never the real ones.
        let hooks = dir.appendingPathComponent("agents")
        try? FileManager.default.createDirectory(at: hooks.appendingPathComponent("claude"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: hooks.appendingPathComponent("codex"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: hooks.appendingPathComponent("opencode"), withIntermediateDirectories: true)
        let settings = hooks.appendingPathComponent("claude/settings.json")
        if !FileManager.default.fileExists(atPath: settings.path) {
            try? Data(claudeSettings.utf8).write(to: settings)
            try? Data(codexConfig.utf8).write(to: hooks.appendingPathComponent("codex/config.toml"))
        }
    }

    static let demoAgents = [
        MakeAgentInfo(kind: .claude, path: "/opt/homebrew/bin/claude", version: "2.1.339"),
        MakeAgentInfo(kind: .codex, path: "/opt/homebrew/bin/codex", version: "0.174.0"),
    ]

    /// What the hooks panel shows as installed in the demo.
    static let demoHookCLIs: [HookInstaller.Agent: HookCLI] = [
        .claude: HookCLI(path: "/opt/homebrew/bin/claude", version: "2.1.339"),
        .codex: HookCLI(path: "/opt/homebrew/bin/codex", version: "0.174.0"),
        .opencode: HookCLI(path: "/opt/homebrew/bin/opencode", version: "2.4.5"),
    ]

    /// The hook command the demo shows (the fixture settings are never run).
    static let hookExecutable = "/opt/homebrew/bin/glancectl"

    /// Where the hooks of each agent go in the demo.
    static func hookTarget(_ agent: HookInstaller.Agent) -> String? {
        guard let dir else { return nil }
        switch agent {
        case .claude: return dir.appendingPathComponent("agents/claude/settings.json").path
        case .codex: return dir.appendingPathComponent("agents/codex").path
        case .opencode: return dir.appendingPathComponent("agents/opencode").path
        }
    }

    static func prepare(_ engine: GlanceEngine) {
        var ids = engine.boards.filter { $0.kind == .virtual }.map(\.id)
        if ids.isEmpty {
            ids.append(engine.addVirtualBoard(name: "Desk"))
            ids.append(engine.addVirtualBoard(name: "Shelf"))
            ids.append(engine.addVirtualBoard(name: "Side"))
        }
        if ids.count > 1 {
            engine.setTheme(ids[1], "amber")
            engine.setPages(ids[1], ["clock", "radar", "pulse", "burn", "vitals", "matrix", ScreenMirror.pageID])
        }
        if ids.count > 2 {
            engine.setPages(ids[2], ["deck", "playing", "clock", "vitals"])
            // The three as one wall, each showing its own pages for now.
            var wall = WallSettings(row: Array(ids.prefix(3)))
            wall.spacingX = 1.5
            engine.setWall(wall)
        }
        // A page made last week, installed; the hooks of one agent installed.
        if let target = hookTarget(.claude) {
            let installer = HookInstaller(agent: .claude, executable: hookExecutable, target: target)
            if let plan = try? installer.plan() { try? HookInstaller.apply(plan) }
        }
        let boards = ids
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
            for (i, id) in boards.enumerated() { engine.showPage(id, page: i == 0 ? "cockpit" : i == 1 ? "clock" : "deck") }
            postCards(engine, board: boards.first)
            reportAgents(engine)
            startWiFiBoard(engine)
            makePages(engine, board: boards.count > 2 ? boards[2] : nil)
        }
    }

    /// The Wi-Fi stand-in joins once the engine listens.
    private static func startWiFiBoard(_ engine: GlanceEngine) {
        guard let board = standIn else { return }
        for _ in 0..<50 where !engine.wirelessHostStatus.running { Thread.sleep(forTimeInterval: 0.1) }
        if !engine.wirelessHostStatus.running {
            LogFile.shared.write("demo: the wireless listener did not start: \(engine.wirelessHostStatus.error ?? "?")")
        }
        board.start()
        let id = board.id
        for _ in 0..<150 where engine.board(id)?.status != .live { Thread.sleep(forTimeInterval: 0.1) }
        LogFile.shared.write("demo: Wi-Fi board \(engine.board(id)?.status.label ?? "missing")")
        engine.rename(id, to: "Kitchen")
        engine.setPages(id, ["clock", "playing", "vitals", "radar"])
        engine.setTheme(id, "matrix")
        engine.showPage(id, page: "vitals")
    }

    /// One page made and installed, then one made and left for the user to approve.
    private static func makePages(_ engine: GlanceEngine, board: String?) {
        let maker = engine.maker
        if let job = try? maker.start(MakeRequest(prompt: madePrompt, agent: .claude, origin: "studio")) {
            for _ in 0..<300 where job.snapshot().status == .working { Thread.sleep(forTimeInterval: 0.1) }
            if let sha = job.snapshot().trust?.sha256 { _ = try? maker.approve(job.id, by: "studio", sha256: sha) }
        }
        _ = try? maker.start(MakeRequest(prompt: makePrompt, agent: .claude, boards: board.map { [$0] } ?? [], origin: "studio"))
    }

    /// A few cards through the real control API, as an agent would.
    private static func postCards(_ engine: GlanceEngine, board: String?) {
        guard let client = client(engine) else { return }
        func post(_ path: String, _ fields: [String: JSONValue]) {
            var body = fields
            if let board { body["board"] = .string(board) }
            do { _ = try client.call("POST", path, .object(body)) } catch { LogFile.shared.write("demo: \(path): \(error)") }
        }
        post("/v1/notify", [
            "title": .string("Deploy finished"), "body": .string("api-gateway v2.14 is live on prod-eu."),
            "tone": .string("ok"), "source": .string("ci"),
        ])
        post("/v1/progress", [
            "id": .string("migration"), "title": .string("Backfill orders"), "value": .number(0.62),
            "detail": .string("1.24M of 2M rows"),
        ])
    }

    /// Claude Code and Codex sessions through `/v1/agents`, exactly as their
    /// hooks report them; the permission request is kept alive by polling,
    /// as the waiting hook does.
    private static func reportAgents(_ engine: GlanceEngine) {
        guard let client = client(engine) else { return }
        let now = Date().timeIntervalSince1970
        func report(_ fields: [(String, JSONValue)]) -> JSONValue? {
            do { return try client.call("POST", "/v1/agents/report", .object(fields)) } catch {
                LogFile.shared.write("demo: agent report: \(error)")
                return nil
            }
        }
        _ = report([("agent", "claude"), ("session", "demo-claude-1"), ("event", "start"), ("at", .number(now - 900)),
                    ("directory", "/Users/sam/code/billing-api"), ("model", "claude-sonnet-5"), ("title", "Webhook retries on the job queue")])
        _ = report([("agent", "claude"), ("session", "demo-claude-1"), ("event", "tool"), ("at", .number(now - 6)),
                    ("tool", .object([("name", "Bash"), ("id", "toolu_01"), ("input", .object([("command", "swift test --filter WebhookRetryTests")]))])),
                    ("activity", "running swift test"), ("cost", .number(0.83))])
        _ = report([("agent", "codex"), ("session", "demo-codex-1"), ("event", "start"), ("at", .number(now - 420)),
                    ("directory", "/srv/infra"), ("model", "gpt-5.1-codex-mini"), ("title", "Pin the base images in every Dockerfile")])
        _ = report([("agent", "codex"), ("session", "demo-codex-1"), ("event", "tool"), ("at", .number(now - 3)),
                    ("tool", .object([("name", "apply_patch"), ("id", "call_7")])), ("activity", "patching docker/api.Dockerfile"),
                    ("tokens", .object([("input", 18400), ("output", 2100), ("cumulative", true)]))])
        _ = report([("agent", "claude"), ("session", "demo-claude-2"), ("event", "start"), ("at", .number(now - 300)),
                    ("directory", "/Users/sam/code/glance"), ("model", "claude-opus-5.5"), ("title", "Tag the firmware release")])
        // OpenCode in a plain terminal, as its plugin reports it.
        _ = report([("agent", "opencode"), ("session", "demo-opencode-1"), ("event", "start"), ("at", .number(now - 380)),
                    ("directory", "/Users/sam/code/storefront"), ("model", "anthropic/claude-sonnet-5"), ("title", "Wishlist on the product page")])
        _ = report([("agent", "opencode"), ("session", "demo-opencode-1"), ("event", "tool"), ("at", .number(now - 5)),
                    ("tool", .object([("name", "shell"), ("id", "call_41"), ("input", .object([("command", "npm run test -- wishlist")]))])),
                    ("cost", .number(0.52)), ("tokens", .object([("input", 28400), ("output", 4300), ("cumulative", true)]))])
        let asked = report([("agent", "claude"), ("session", "demo-claude-2"), ("event", "permission"), ("at", .number(now - 12)),
                            ("permission", .object([("action", "Bash"), ("title", "Run a command"), ("detail", "git push origin v0.3.0"),
                                                    ("always", .array(["Bash(git push:*)"]))])),
                            ("wait", true), ("timeout", 1800), ("capabilities", .array(["approve"]))])
        guard let request = asked?["request"]?.string else { return }
        Thread.detachNewThread {
            while true {
                guard let r = try? client.call("GET", "/v1/agents/requests/\(request)?wait=20"), r["status"]?.string == "pending" else { return }
            }
        }
    }

    private static func client(_ engine: GlanceEngine) -> ControlClient? {
        let status = engine.controlServerStatus
        guard status.running, let url = status.url.flatMap(URL.init(string:)), let port = url.port, let token = status.token else { return nil }
        return ControlClient(host: "127.0.0.1", port: UInt16(port), token: token, timeout: 25)
    }

    // MARK: Files

    static let deckJSON = """
        {
          "columns": 4,
          "rows": 3,
          "pages": [
            { "name": "Desk", "keys": [
              { "label": "Prev", "icon": "previous", "media": "previous" },
              { "label": "Play", "icon": "play", "iconLit": "pause", "media": "play-pause", "state": "playing" },
              { "label": "Next", "icon": "next", "media": "next" },
              { "label": "Mute", "icon": "volume", "iconLit": "mute", "tone": "danger", "media": "mute", "state": { "probe": "muted", "show": true } },
              { "label": "Build", "icon": "code", "tone": "ok", "run": "make -j8", "cwd": "~/code/billing-api", "timeout": 600 },
              { "label": "Tests", "icon": "test", "tone": "warn", "run": "swift test 2>&1 | tail -1", "cwd": "~/code/glance", "timeout": 900 },
              { "label": "PRs", "icon": "git", "open": "https://github.com/pulls" },
              { "label": "Docs", "icon": "browser", "open": "https://developer.apple.com/documentation" },
              { "label": "Agents", "icon": "agent", "tone": "accent2", "page": "cockpit" },
              { "label": "Playing", "icon": "music", "tone": "accent2", "page": "playing" },
              { "label": "Shot", "icon": "monitor", "keys": "cmd+shift+4" },
              { "label": "Lock", "icon": "lock", "tone": "warn", "keys": "ctrl+cmd+q", "confirm": "hold" }
            ] }
          ]
        }
        """

    static let claudeSettings = """
        {
          "model": "sonnet",
          "permissions": {
            "allow": ["Bash(swift build:*)", "Bash(swift test:*)"]
          },
          "hooks": {
            "Stop": [
              { "hooks": [{ "type": "command", "command": "afplay /System/Library/Sounds/Glass.aiff" }] }
            ]
          }
        }

        """

    static let codexConfig = """
        model = "gpt-5.1-codex-mini"
        approval_policy = "on-request"

        [projects."/Users/sam/code/glance"]
        trust_level = "trusted"

        """

    static let thisMacWidget = """
        #!/bin/sh
        # glance: interval=60 title="This Mac"
        #
        # How long this computer has been up, its load, and how full the start-up disk is.
        up=$(uptime | sed -E 's/.*up +//; s/, *[0-9]+ users?.*//; s/,.*//' | tr -s ' ' | tr '[:lower:]' '[:upper:]')
        load=$(uptime | sed -E 's/.*load averages?: *//' | tr -s ', ' ' ' | cut -d' ' -f1)
        used=$(df -k / | awk 'NR==2 { gsub("%", "", $5); print $5 }')
        fill=$(awk -v u="$used" 'BEGIN { printf "%.2f", u / 100 }')
        tone=ok
        [ "$used" -ge 80 ] && tone=warn
        [ "$used" -ge 92 ] && tone=danger
        tr -d '\\n' <<JSON
        [{"op":"background"},{"op":"header","title":"THIS MAC","trailing":"$(date +%H:%M)"},
         {"op":"panel","x":8,"y":30,"w":148,"h":78,"title":"UP","tone":"accent"},
         {"op":"text","text":"$up","x":82,"y":62,"font":"title","color":"accent","align":"center","maxWidth":136},
         {"op":"panel","x":164,"y":30,"w":148,"h":78,"title":"LOAD","tone":"accent2"},
         {"op":"text","text":"$load","x":238,"y":62,"font":"title","color":"accent2","align":"center","maxWidth":136},
         {"op":"panel","x":8,"y":116,"w":304,"h":94,"title":"START-UP DISK","tone":"$tone"},
         {"op":"bar","x":20,"y":150,"w":280,"h":18,"value":$fill,"tone":"$tone"},
         {"op":"text","text":"$used% USED","x":20,"y":182,"font":"label","color":"text"}]
        JSON
        echo

        """

    static let weekWidget = """
        #!/bin/sh
        # glance: interval=30 title="Week"
        #
        # A calm clock with the ISO week number.
        week=$(date +%V)
        hm=$(date +%H%M)
        day=$(date +%A | tr '[:lower:]' '[:upper:]')
        when=$(date '+%d %B' | tr '[:lower:]' '[:upper:]')
        left=$((7 - $(date +%u)))
        echo "[{\\"op\\":\\"background\\"},{\\"op\\":\\"header\\",\\"title\\":\\"WEEK $week\\",\\"trailing\\":\\"$left DAYS LEFT\\"},{\\"op\\":\\"text\\",\\"text\\":\\"${hm%??}\\",\\"x\\":112,\\"y\\":62,\\"font\\":\\"displayLarge\\",\\"color\\":\\"accent\\",\\"align\\":\\"center\\"},{\\"op\\":\\"text\\",\\"text\\":\\"${hm#??}\\",\\"x\\":212,\\"y\\":62,\\"font\\":\\"displayLarge\\",\\"color\\":\\"accent2\\",\\"align\\":\\"center\\"},{\\"op\\":\\"text\\",\\"text\\":\\"$day\\",\\"x\\":160,\\"y\\":166,\\"font\\":\\"title\\",\\"color\\":\\"text\\",\\"align\\":\\"center\\"},{\\"op\\":\\"text\\",\\"text\\":\\"$when\\",\\"x\\":160,\\"y\\":194,\\"font\\":\\"label\\",\\"color\\":\\"dim\\",\\"align\\":\\"center\\"}]"

        """
}
#endif
