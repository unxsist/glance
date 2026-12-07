#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceControl
import GlanceRuntime
import SwiftUI

struct AccessTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var showToken = false
    @State private var path: [String] = []
    @State private var linkMessage: (ok: Bool, text: String)?

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 16) {
                    serverPanel
                    toolsPanel
                }
                VStack(alignment: .leading, spacing: 16) {
                    mcpPanel
                    tryPanel
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
        .task { path = await CLITools.loginPath() }
    }

    // MARK: Control API

    private var serverPanel: some View {
        let c = model.control
        return HUDPanel(title: "Control API", tone: c.running ? .ok : .danger, highlighted: !c.running, trailing: c.running ? "running" : "off") {
            if c.running {
                Fact(key: "Address", value: c.url ?? "?", mono: true)
                HStack(alignment: .firstTextBaseline) {
                    Caption(text: "Token").frame(width: 92, alignment: .leading)
                    Text(showToken ? (c.token ?? "") : String(repeating: "•", count: 20)).font(HUDFont.mono(12)).textSelection(.enabled)
                    Spacer()
                    Button(showToken ? "Hide" : "Show") { showToken.toggle() }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                    CopyButton(text: c.token ?? "")
                }
                Fact(key: "Listening", value: model.config.control.lan ? "on every interface (LAN), token required" : "this Mac only")
                if let studio = model.engine.studioURL {
                    HStack(alignment: .firstTextBaseline) {
                        Caption(text: "Browser").frame(width: 92, alignment: .leading)
                        Text("The same studio as a web page, also for your phone when LAN access is on.")
                            .font(HUDFont.label(11)).foregroundStyle(palette.dim)
                        Spacer()
                        Button("Open") { NSWorkspace.shared.open(studio) }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                        CopyButton(text: studio.absoluteString)
                    }
                }
                Text("glancectl and the MCP server on this Mac read the address and token from \(ControlConfig.defaultPath.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")), so they need no setup.")
                    .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            } else {
                Text(c.error.map { "It failed to start: \($0)" } ?? "It is turned off. Agents cannot reach the boards.")
                    .font(HUDFont.label(12)).foregroundStyle(palette.danger)
                Button("Settings") { model.tab = .settings }.buttonStyle(HUDButtonStyle(compact: true))
            }
        }
    }

    // MARK: Command-line tools

    private var toolsPanel: some View {
        let folders = CLITools.folders(path: path)
        let linked = CLITools.names.compactMap { CLITools.linked($0, in: folders) }
        return HUDPanel(title: "Command-line tools", trailing: linked.count == CLITools.names.count ? "linked" : nil) {
            Text("glancectl puts cards, questions and drawings on the boards from any script; glanced runs the engine without the app.")
                .font(HUDFont.label(12)).foregroundStyle(palette.text.opacity(0.85))
            ForEach(CLITools.names, id: \.self) { name in
                HStack {
                    Text(name).font(HUDFont.mono(13))
                    Spacer()
                    if let url = CLITools.linked(name, in: folders) {
                        Chip(text: "linked", tone: .ok)
                        Text(url.deletingLastPathComponent().path).font(HUDFont.mono(11)).foregroundStyle(palette.dim)
                    } else if AppPaths.tool(name) == nil {
                        Chip(text: "not bundled", tone: .danger)
                    } else {
                        Chip(text: "not on PATH", tone: .dim)
                    }
                }
            }
            Caption(text: "Link into").padding(.top, 4)
            ForEach(folders) { folder in
                HStack(spacing: 8) {
                    Text(folder.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(HUDFont.mono(12))
                    if folder.onPath { Chip(text: "on PATH", tone: .ok) } else { Chip(text: "not on PATH", tone: .dim) }
                    if !folder.writable { Chip(text: "needs admin", tone: .warn) }
                    Spacer()
                    Button("Link here") { link(folder) }
                        .buttonStyle(HUDButtonStyle(tone: folder.onPath && folder.writable ? .accent : .dim, compact: true))
                        .disabled(!folder.writable)
                }
            }
            if let linkMessage {
                Text(linkMessage.text).font(HUDFont.label(12)).foregroundStyle(linkMessage.ok ? palette.ok : palette.danger)
            }
            if let tool = AppPaths.tool("glancectl") {
                Text("Or by hand:").font(HUDFont.label(11)).foregroundStyle(palette.dim)
                CodeBlock(text: "ln -sf '\(tool.path)' /usr/local/bin/glancectl")
            }
        }
    }

    private func link(_ folder: CLITools.Folder) {
        do {
            try CLITools.link(into: folder.url)
            linkMessage = (true, "Linked into \(folder.url.path)." + (folder.onPath ? "" : " Add it to your PATH to use the commands."))
        } catch {
            linkMessage = (false, "\(error)")
        }
    }

    // MARK: MCP

    private var mcpPanel: some View {
        HUDPanel(title: "Give agents the screen (MCP)") {
            Text("Add Glance as an MCP server and agents get glance_notify, glance_ask, glance_draw, glance_image and glance_screenshot.")
                .font(HUDFont.label(12)).foregroundStyle(palette.text.opacity(0.85))
            snippet("OpenCode · ~/.config/opencode/opencode.json", Snippets.opencode)
            snippet("OpenCode · one command", Snippets.opencodeCommand)
            snippet("Claude Code", Snippets.claude)
            snippet("Codex · ~/.codex/config.toml", Snippets.codex)
            Text("From another machine, add GLANCE_HOST (this Mac's name and port \(controlPort)) and GLANCE_TOKEN to the server's environment, and turn on LAN access in Settings.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
        }
    }

    private var controlPort: String {
        guard let url = model.control.url, let port = URL(string: url)?.port else { return "47474" }
        return String(port)
    }

    private func snippet(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Caption(text: title)
                Spacer()
                CopyButton(text: text)
            }
            CodeBlock(text: text)
        }
    }

    private var tryPanel: some View {
        HUDPanel(title: "Try it") {
            Text("With the tools linked, from any terminal:").font(HUDFont.label(12)).foregroundStyle(palette.dim)
            CodeBlock(text: "glancectl notify \"Build passed\" \"main is green\" --tone ok\nglancectl ask \"Deploy now?\" Yes Later\nglancectl screenshot --out board.png")
            Button("Send a test card") { model.testCard() }
                .buttonStyle(HUDButtonStyle(compact: true))
        }
    }
}

enum Snippets {
    static let opencode = """
        {
          "$schema": "https://opencode.ai/config.json",
          "mcp": {
            "servers": {
              "glance": {
                "type": "local",
                "command": ["glancectl", "mcp"],
                "timeout": { "execution": 3600000 }
              }
            }
          }
        }
        """
    static let opencodeCommand = "opencode mcp add glance --global -- glancectl mcp"
    static let claude = "claude mcp add --transport stdio --scope user glance -- glancectl mcp"
    static let codex = """
        [mcp_servers.glance]
        command = "glancectl"
        args = ["mcp"]
        env_vars = ["GLANCE_HOST", "GLANCE_TOKEN"]
        tool_timeout_sec = 3600
        """
}

extension AppModel {
    /// A notification card through the real control API, as an agent sends it.
    func testCard() {
        let status = control
        guard status.running, let url = status.url.flatMap(URL.init(string:)), let port = url.port, let token = status.token else { return }
        DispatchQueue.global().async {
            let client = ControlClient(host: "127.0.0.1", port: UInt16(port), token: token, timeout: 3)
            _ = try? client.call("POST", "/v1/notify", .object([
                "title": .string("Hello from the studio"), "body": .string("This card came through the control API."),
                "tone": .string("accent"), "source": .string("glance"), "focus": .bool(true),
            ]))
        }
    }
}
#endif
