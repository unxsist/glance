import Foundation
import GlanceCockpit
import GlanceControl
import GlanceProtocol
import GlanceScreens
import GlanceSerial

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// What the desktop app (desktop/) needs from the studio API beyond boards
/// and agents, so it can do over the socket what the Mac app does in process:
///
/// - the deck: `deck` in the state; `deckKey`, `deckClear`, `deckSwap`,
///   `deckAddPage` and `deckAllow` edit `deck.json` the way the Mac app's Deck
///   tab does (`DeckFileEditor`), and approve a key that runs code
///   (`DeckApprovals`, the same approval a board asks for);
/// - which agents report: `cockpit.reporting` in the state, filled by
///   `hookCheck`; `hookInstall`;
/// - flashing: `firmware` and `flash` in the state; `flash` (port, channel,
///   model), `flashCancel`;
/// - global settings: `night`, `control` (the state already has them).
///
/// The token is what guards all of it, as it guards answering an agent's
/// permission: whoever holds it can already let an agent run a command.
final class StudioApp: @unchecked Sendable {
    let lock = NSLock()

    // Deck: the parsed file, by its stamp.
    var deckStamp: String?
    var deckJSON: StudioJSON = .null

    // Agents found on this computer; refreshed in the background.
    var hooks: [StudioJSON] = []
    var hooksCheckedAt: Date?
    var hooksChecking = false

    // Flash jobs and the last lines each wrote.
    var flashJobs: [String: FlashJob] = [:]
    var flashLog: [String: [String]] = [:]

    /// Where the agents' settings are (HOME, CLAUDE_CONFIG_DIR, CODEX_HOME); tests point it elsewhere.
    nonisolated(unsafe) static var hookEnvironment: [String: String]?
    /// Which agent programs exist; nil looks for them. For tests.
    nonisolated(unsafe) static var hookPrograms: [HookInstaller.Agent]?
    /// Where the firmware images are: `$GLANCE_FIRMWARE` (the desktop app
    /// sets it to its bundled folder), laid out as `docs/flash/` is
    /// (`FirmwareImages`): each board's image and `manifest.json`, and a
    /// `preview/` with the same when the build has a preview.
    nonisolated(unsafe) static var firmwareFolder: URL? = ProcessInfo.processInfo.environment["GLANCE_FIRMWARE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
}

extension Studio {
    // MARK: - State

    /// The parts of the state this file adds.
    func appState() -> [(String, StudioJSON?)] {
        [("deck", deckState()), ("firmware", firmwareState()), ("flash", flashState()), ("mirror", mirrorState()), ("folders", foldersState())]
    }

    // MARK: - Deck

    var deckFile: URL {
        DeskServices.shared.deckFile ?? GlanceConfig.configDirectory.appendingPathComponent("deck.json")
    }

    /// The deck file (or the built-in deck when there is none) as an editor.
    private func deckEditor() throws -> (editor: DeckFileEditor, fromFile: Bool) {
        let file = deckFile
        guard FileManager.default.fileExists(atPath: file.path) else {
            return (DeckFileEditor.starting(platform: currentDeskPlatform().name), false)
        }
        return (try DeckFileEditor(text: String(contentsOf: file, encoding: .utf8)), true)
    }

    private func deckStamp() -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: deckFile.path)
        let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
        return "\(deckFile.path)|\(date)|\(size)|\(DeskServices.shared.approvals.file?.path ?? "")"
    }

    /// The deck belongs to this engine when it sits next to the engine's own
    /// config file. An engine on a config of its own (a test, a second
    /// engine) hands out no deck, and does not read or write another's.
    var ownsDeck: Bool {
        guard let engine else { return false }
        let mine = engine.configURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        return deckFile.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == mine
    }

    /// `{custom, problem, pages: [{name, columns, rows, keys: [key|null]}]}`;
    /// null when the deck is not this engine's (`ownsDeck`).
    func deckState() -> StudioJSON {
        guard ownsDeck else { return .null }
        let stamp = deckStamp()
        app.lock.lock()
        if app.deckStamp == stamp {
            defer { app.lock.unlock() }
            return app.deckJSON
        }
        app.lock.unlock()
        let json = buildDeckState()
        app.lock.lock()
        app.deckStamp = stamp
        app.deckJSON = json
        app.lock.unlock()
        return json
    }

    /// Forgets the cached deck (after an edit or an approval).
    func deckChanged() {
        app.lock.lock()
        app.deckStamp = nil
        app.lock.unlock()
        engine?.redrawBoards(showing: "deck")
        broadcastState(force: false)
    }

    private func buildDeckState() -> StudioJSON {
        let loaded: (editor: DeckFileEditor, fromFile: Bool)
        do {
            loaded = try deckEditor()
        } catch {
            return .object([("custom", true), ("problem", .string("deck.json cannot be read: \(error)")), ("pages", .array([]))])
        }
        let approvals = DeskServices.shared.approvals
        let parsed = parsedKeys(loaded.editor)
        let trust = loaded.fromFile ? DeckFileTrust.problem(with: deckFile) : nil
        let pages: [StudioJSON] = loaded.editor.pages.enumerated().map { p, page in
            let keys: [StudioJSON] = page.keys.enumerated().map { slot, draft in
                guard let draft else { return .null }
                let key = parsed[p]?[slot]
                let file = loaded.editor.json(page: p, slot: slot)
                // A key from the built-in deck is part of Glance and needs no approval.
                let needs = loaded.fromFile && (key?.needsApproval ?? false)
                let approved = needs && key.map { approvals.isApproved($0) } == true
                let check: StudioJSON = {
                    if case .string(let s)? = file?["state"] { return .string(s) }
                    return .null
                }()
                return .object([
                    ("label", .string(draft.label)), ("icon", StudioJSON(draft.icon ?? key?.icon)), ("tone", .string(draft.tone ?? "accent")),
                    ("kind", StudioJSON(draft.kind)), ("value", .string(draft.value)), ("editable", .bool(draft.editable)),
                    ("check", check), ("extras", .array(draft.extras.map { .string($0) })),
                    ("waits", .bool(needs && !approved)), ("allowed", .bool(approved)), ("lit", false),
                    ("runs", .string(key.map { Studio.runs($0, check: check.string) } ?? "")), ("problem", StudioJSON(key?.problem)),
                ])
            }
            return .object([("name", .string(page.name)), ("columns", StudioJSON(page.columns)), ("rows", StudioJSON(page.rows)), ("keys", .array(keys))])
        }
        return .object([("custom", .bool(loaded.fromFile)), ("problem", StudioJSON(trust)), ("pages", .array(pages))])
    }

    /// The keys as the board reads them, by the file's page and slot. The
    /// parser splits a long page; its pages map back to the file's by name.
    private func parsedKeys(_ editor: DeckFileEditor) -> [Int: [Int: DeckKey]] {
        guard let doc = try? DeckParser.parse(Data(editor.text.utf8)) else { return [:] }
        var out: [Int: [Int: DeckKey]] = [:]
        for (p, filePage) in editor.pages.enumerated() {
            let page = doc.pages.first { $0.name == filePage.name } ?? (p < doc.pages.count ? doc.pages[p] : nil)
            var keys: [Int: DeckKey] = [:]
            for (i, key) in (page?.keys ?? []).enumerated() { if let key { keys[i] = key } }
            out[p] = keys
        }
        return out
    }

    /// What an approval covers, a line per part: "make -j8", "hold open: …", "lit when: …".
    static func runs(_ key: DeckKey, check: String?) -> String {
        var parts: [String] = []
        if let a = key.action, a.needsApproval { parts.append(a.summary) }
        if let h = key.hold, h.needsApproval { parts.append("hold " + h.summary) }
        if let check, check != key.action.map({ $0.summary.replacingOccurrences(of: "run: ", with: "") }) { parts.append("lit when: \(check)") }
        return parts.joined(separator: "\n").replacingOccurrences(of: "run: ", with: "")
    }

    private func editDeck(_ change: (inout DeckFileEditor) throws -> Void) throws {
        var (editor, _) = try deckEditor()
        try change(&editor)
        do {
            try DeckFileEditor.write(editor.text, to: deckFile)
        } catch {
            throw StudioError("\(error)")
        }
        deckChanged()
    }

    private static func slot(_ json: StudioJSON, _ name: String, in editor: DeckFileEditor, page: Int) throws -> Int {
        guard let s = json[name]?.int, s >= 0 else { throw StudioError("missing \(name)") }
        let p = editor.pages[page]
        guard s < p.columns * p.rows else { throw StudioError("page \(p.name) has \(p.columns * p.rows) keys") }
        return s
    }

    private static func page(_ json: StudioJSON, in editor: DeckFileEditor) throws -> Int {
        guard let p = json["page"]?.int, p >= 0, p < editor.pages.count else { throw StudioError("no such deck page") }
        return p
    }

    /// Runs a deck command; false when `op` is not one.
    func performDeck(_ op: String, _ json: StudioJSON) throws -> Bool {
        guard op.hasPrefix("deck") else { return false }
        guard ownsDeck else { throw StudioError("this engine's config is not next to deck.json; edit the deck where it is") }
        switch op {
        case "deckKey":
            guard let key = json["key"], case .object = key else { throw StudioError("missing key") }
            let label = String((key["label"]?.string ?? "").prefix(24))
            let kind = key["kind"]?.string
            if let kind, !DeckFileEditor.simpleKinds.contains(kind) { throw StudioError("a key's action is one of \(DeckFileEditor.simpleKinds.joined(separator: ", "))") }
            let tone = key["tone"]?.string
            if let tone, !DeckFileEditor.tones.contains(tone) { throw StudioError("tone is one of \(DeckFileEditor.tones.joined(separator: ", "))") }
            try editDeck { editor in
                let p = try Studio.page(json, in: editor)
                let s = try Studio.slot(json, "slot", in: editor, page: p)
                var draft = editor.pages[p].keys[s] ?? DeckKeyDraft(label: "")
                draft.label = label
                draft.icon = key["icon"]?.string
                draft.tone = tone
                if draft.editable {
                    draft.kind = kind
                    draft.value = key["value"]?.string ?? ""
                }
                editor.set(page: p, slot: s, draft)
                // "check": a command whose success lights the key (`"state": "…"`). Absent: left alone.
                if let check = key["check"] {
                    guard var root = try? OrderedJSON.parse(editor.text), var pages = root["pages"]?.array,
                          var keys = pages[p]["keys"]?.array, s < keys.count else { return }
                    if case .object? = keys[s]["state"] { throw StudioError("this key's state is more than a command; edit it in deck.json") }
                    let command = check.string.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                    keys[s]["state"] = command.isEmpty ? nil : .string(command)
                    pages[p]["keys"] = .array(keys)
                    root["pages"] = .array(pages)
                    editor = try DeckFileEditor(text: root.pretty())
                }
            }
        case "deckClear":
            try editDeck { editor in
                let p = try Studio.page(json, in: editor)
                editor.clear(page: p, slot: try Studio.slot(json, "slot", in: editor, page: p))
            }
        case "deckSwap":
            try editDeck { editor in
                let p = try Studio.page(json, in: editor)
                editor.swap(page: p, try Studio.slot(json, "a", in: editor, page: p), try Studio.slot(json, "b", in: editor, page: p))
            }
        case "deckAddPage":
            let name = String((json["name"]?.string ?? "").trimmingCharacters(in: .whitespaces).prefix(24))
            try editDeck { editor in editor.addPage(name: name.isEmpty ? "Page \(editor.pages.count + 1)" : name) }
        case "deckAllow":
            let (editor, fromFile) = try deckEditor()
            let p = try Studio.page(json, in: editor)
            let s = try Studio.slot(json, "slot", in: editor, page: p)
            guard fromFile, let key = parsedKeys(editor)[p]?[s] else { throw StudioError("no such key") }
            guard key.needsApproval else { throw StudioError("this key runs nothing that needs an Allow") }
            if let problem = DeckFileTrust.problem(with: deckFile) { throw StudioError("\(problem); nothing in it can run") }
            DeskServices.shared.approvals.approve(key)
            deckChanged()
        default:
            return false
        }
        return true
    }

    // MARK: - Agents that report

    /// `[{kind, name, state, current, target, version, detail, problem}]`
    /// for the agent programs on this computer: `reporting` (our hook is
    /// in; `current` false when it is outdated), `self` (OpenCode and T3
    /// Code, found by themselves) or `silent` (installed, no hook yet).
    /// `target` is the settings it changes (`~` for the home folder).
    /// `detail` replaces the usual line when there is more to say, and
    /// `problem` marks it as something in the way. The hooks are empty until
    /// a client asks for a look (`hookCheck`): looking runs the programs and
    /// reads their settings, which an engine should do only for someone who
    /// wants to know. T3 Code's row is the source's live state, and is there
    /// whenever T3 Code has run on this computer or a server is listed.
    func reportingState() -> StudioJSON {
        app.lock.lock()
        let hooks = app.hooks
        app.lock.unlock()
        return .array(hooks + [t3Row()].compactMap { $0 })
    }

    /// What the T3 Code source finds, as a row of `reporting`.
    func t3Row() -> StudioJSON? {
        guard let status = engine?.agents.t3?.status else { return nil }
        let detail: String?
        var problem = false
        switch status.state {
        case "absent": return nil
        case "live": detail = nil
        case "off": detail = "Turned off in t3.json"
        case "stopped": detail = "Not running. Its threads show up here while T3 Code runs"
        case "starting": detail = "Found. Signing in to read its threads"
        default:
            detail = status.detail ?? "Its threads cannot be read now"
            problem = true
        }
        let version = (status.servers.first { $0.isLocal } ?? status.servers.first)?.version
        return .object([("kind", "t3"), ("name", .string(T3Reducer.appName)), ("state", "self"), ("current", .bool(true)),
                        ("target", .null), ("version", StudioJSON(version)), ("detail", StudioJSON(detail)), ("problem", .bool(problem))])
    }

    /// Looks again in the background, unless a look is running or was made in the last few seconds.
    func startHookCheck() {
        app.lock.lock()
        let fresh = app.hooksCheckedAt.map { Date().timeIntervalSince($0) < 5 } ?? false
        let start = !fresh && !app.hooksChecking
        if start { app.hooksChecking = true }
        app.lock.unlock()
        if start { DispatchQueue.global(qos: .utility).async { [weak self] in self?.checkHooks() } }
    }

    func checkHooks() {
        let environment = StudioApp.hookEnvironment ?? ProcessInfo.processInfo.environment
        let programs = StudioApp.hookPrograms
        var list: [StudioJSON] = []
        for agent in [HookInstaller.Agent.claude, .opencode, .codex] {
            let cli = programs == nil ? HookCLI.detect(agent) : nil
            let present = programs.map { $0.contains(agent) } ?? cli?.installed ?? false
            guard present else { continue }
            let state: String
            var current = true
            let installer = HookInstaller(agent: agent, executable: Studio.glancectl(), environment: environment)
            if agent == .opencode {
                state = "self"
            } else if installer.isInstalled() {
                state = "reporting"
                current = (try? installer.plan())?.allSatisfy { !$0.changed } ?? false
            } else {
                state = "silent"
            }
            list.append(.object([("kind", .string(agent.rawValue)), ("name", .string(agent.displayName)), ("state", .string(state)),
                                 ("current", .bool(current)), ("target", .string(Studio.shownPath(agent == .opencode ? installer.place : installer.target))),
                                 ("version", StudioJSON(cli?.version))]))
        }
        app.lock.lock()
        let changed = list != app.hooks
        app.hooks = list
        app.hooksCheckedAt = Date()
        app.hooksChecking = false
        app.lock.unlock()
        if changed { broadcastState(force: false) }
    }

    /// `glancectl` next to this engine (the desktop app ships them side by
    /// side), else the name for PATH.
    static func glancectl() -> String {
        let name = "glancectl" + (ProcessInfo.processInfo.environment["OS"] == "Windows_NT" ? ".exe" : "")
        if let me = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let next = me.deletingLastPathComponent().appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: next.path) { return next.path }
        }
        return "glancectl"
    }

    func performHooks(_ op: String, _ json: StudioJSON) throws -> Bool {
        if op == "hookCheck" {
            startHookCheck()
            return true
        }
        guard op == "hookInstall" else { return false }
        guard let name = json["agent"]?.string, let agent = HookInstaller.Agent(rawValue: name) else { throw StudioError("agent is claude or codex") }
        guard agent != .opencode else { throw StudioError("OpenCode reports by itself; nothing to install") }
        let environment = StudioApp.hookEnvironment ?? ProcessInfo.processInfo.environment
        let installer = HookInstaller(agent: agent, executable: Studio.glancectl(), environment: environment)
        do {
            try HookInstaller.apply(try installer.plan())
        } catch {
            throw StudioError("\(error)")
        }
        checkHooks()
        return true
    }

    // MARK: - Flash

    /// `{channels: [name], stable: {version, models}, preview: {version, models}, models: [{id, model, screen}]}`.
    /// `channels` lists the channels this build has images in, stable
    /// first: `["stable"]` as published now, so the apps show no choice.
    /// A channel's `version` is its ESP32-2432S024 image's (null when it has
    /// none); its `models` maps each board model id (`2432s024`, `2432s028`)
    /// to `{version}`, or null where this build has no image for that
    /// model. A channel without any image is null.
    func firmwareState() -> StudioJSON {
        let models = StudioJSON.array(BoardModel.allCases.map { b in
            .object([("id", .string(b.slug)), ("model", .string(b.model)), ("screen", .string(b.screenSize))])
        })
        guard let folder = StudioApp.firmwareFolder else {
            return .object([("channels", .array([])), ("stable", .null), ("preview", .null), ("models", models)])
        }
        let images = FirmwareImages(folder: folder)
        func channel(_ c: FirmwareImages.Channel) -> StudioJSON {
            let any = BoardModel.allCases.contains { images.image(c, $0) != nil }
            guard any else { return .null }
            let perBoard = BoardModel.allCases.map { b -> (String, StudioJSON?) in
                (b.slug, images.image(c, b) == nil ? .null : .object([("version", StudioJSON(images.version(c, b)))]))
            }
            return .object([("version", StudioJSON(images.version(c, .esp32_2432S024))), ("models", .object(perBoard))])
        }
        return .object([("channels", .array(images.channels.map { .string($0.rawValue) })),
                        ("stable", channel(.stable)), ("preview", channel(.preview)), ("models", models)])
    }

    /// The flash jobs: `[{port, image, phase, stage, fraction, chip, error, log}]`.
    func flashState() -> StudioJSON {
        guard let engine else { return .array([]) }
        app.lock.lock()
        let logs = app.flashLog
        app.lock.unlock()
        return .array(engine.flashStatus.sorted { $0.port < $1.port }.map { s in
            var phase = "running", chip: String?, error: String?
            switch s.phase {
            case .running: phase = "running"
            case .done(let c): phase = "done"; chip = c
            case .failed(let m): phase = "failed"; error = m
            case .cancelled: phase = "cancelled"
            }
            return .object([("port", .string(s.port)), ("image", .string(s.image)), ("phase", .string(phase)), ("stage", .string(s.stage)),
                            ("fraction", .number((s.fraction * 1000).rounded() / 1000)), ("chip", StudioJSON(chip)), ("error", StudioJSON(error)),
                            ("log", .array((logs[s.port] ?? []).map { .string($0) }))])
        })
    }

    func performFlash(_ op: String, _ json: StudioJSON) throws -> Bool {
        guard let engine else { return false }
        switch op {
        case "flash":
            guard let port = json["port"]?.string, !port.isEmpty else { throw StudioError("missing port") }
            let channel = json["channel"]?.string ?? "stable"
            guard let folder = StudioApp.firmwareFolder else { throw StudioError("this engine has no firmware images (GLANCE_FIRMWARE)") }
            let images = FirmwareImages(folder: folder)
            if let why = images.unavailable(channel) { throw StudioError(why) }
            guard engine.serialPorts.contains(where: { $0.path == port }) else { throw StudioError("nothing is plugged in on \(port)") }
            // The board: as asked, else what the board on that port said it
            // is, else the 2.4" (what this command flashed before there was
            // a choice).
            var requested: BoardModel?
            if let name = json["model"]?.string, !name.isEmpty {
                guard let b = BoardModel(name: name) else { throw StudioError("unknown board model \(name); models are \(BoardModel.allCases.map(\.slug).joined(separator: ", "))") }
                requested = b
            }
            let board = FirmwareImages.board(requested: requested, reported: engine.reportedBoard(onPort: port)) ?? .esp32_2432S024
            guard let image = FirmwareImages.Channel(rawValue: channel).flatMap({ images.image($0, board) }) else {
                throw StudioError("no \(channel) firmware image for the \(board.displayName) in this build")
            }
            app.lock.lock()
            let busy = app.flashJobs[port] != nil
            if !busy { app.flashLog[port] = [] }
            app.lock.unlock()
            if busy { throw StudioError("\(port) is being flashed") }
            let job = engine.flash(port: port, image: image, callbackQueue: DispatchQueue.global(qos: .utility),
                                   log: { [weak self] line in
                                       guard let self else { return }
                                       self.app.lock.lock()
                                       self.app.flashLog[port, default: []].append(line)
                                       if self.app.flashLog[port]!.count > 60 { self.app.flashLog[port]!.removeFirst() }
                                       self.app.lock.unlock()
                                       self.broadcastState(force: false)
                                   },
                                   completion: { [weak self] _ in
                                       guard let self else { return }
                                       self.app.lock.lock()
                                       self.app.flashJobs[port] = nil
                                       self.app.lock.unlock()
                                       self.broadcastState(force: false)
                                   })
            app.lock.lock()
            app.flashJobs[port] = job
            app.lock.unlock()
        case "flashCancel":
            guard let port = json["port"]?.string else { throw StudioError("missing port") }
            app.lock.lock()
            let job = app.flashJobs[port]
            app.lock.unlock()
            guard let job else { throw StudioError("nothing is being flashed on \(port)") }
            job.cancel()
        default:
            return false
        }
        return true
    }

    // MARK: - Settings

    func performSettings(_ op: String, _ json: StudioJSON) throws -> Bool {
        guard let engine else { return false }
        switch op {
        case "night":
            let start = json["start"]?.int, end = json["end"]?.int, level = json["level"]?.double
            for m in [start, end].compactMap({ $0 }) where m < 0 || m >= 24 * 60 { throw StudioError("start and end are minutes after midnight") }
            if let level, !(level.isFinite && level >= 0 && level <= 1) { throw StudioError("level is 0 to 1") }
            engine.updateConfiguration { c in
                if let start { c.night.start = start }
                if let end { c.night.end = end }
                if let level { c.night.level = level }
            }
        case "control":
            let lan = json["lan"]?.bool, port = json["port"]?.int
            guard lan != nil || port != nil else { throw StudioError("missing lan or port") }
            if let port, !(1024...65535).contains(port) { throw StudioError("port is 1024 to 65535") }
            engine.updateConfiguration { c in
                if let lan { c.control.lan = lan }
                if let port { c.control.port = UInt16(port) }
            }
        default:
            return false
        }
        return true
    }
}
