#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceControl
import GlanceRuntime
import SwiftUI

/// Claude Code and Codex report to Glance through hooks in their own
/// settings, OpenCode through a plugin file in its plugins folder. This
/// shows which CLIs are installed, whether the hooks are in, and exactly
/// what installing or removing would change, before it does.
struct HooksPanel: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.palette) private var palette
    @State private var agents: [HookInstaller.Agent: HookCLI] = [:]
    @State private var status: [HookInstaller.Agent: HookState] = [:]
    @State private var preview: Preview?
    @State private var message: (ok: Bool, text: String)?

    struct HookState: Equatable {
        var installed: Bool
        var current: Bool
        var target: String
    }

    struct Preview: Identifiable {
        var agent: HookInstaller.Agent
        var remove: Bool
        var changes: [HookInstaller.Change]
        var id: String { agent.rawValue + (remove ? "-remove" : "") }
    }

    var body: some View {
        HUDPanel(title: "Agent hooks", trailing: "Claude Code · Codex") {
            Text("OpenCode is found by itself: nothing to install. Claude Code and Codex need a hook in their settings that tells Glance what they do and lets you allow requests from a board.")
                .font(HUDFont.label(11)).foregroundStyle(palette.dim)
            // OpenCode is followed through its own server, so it has no row
            // here. Its plugin (for a server Glance cannot reach) is installed
            // with `glancectl hooks install opencode` only.
            ForEach(HookInstaller.Agent.allCases.filter { $0 != .opencode }, id: \.self) { agent in
                row(agent)
            }
            if let preview {
                PreviewBlock(preview: preview, apply: { apply(preview) }, cancel: { self.preview = nil })
            }
            if let message {
                Text(message.text).font(HUDFont.label(11, bold: true)).foregroundStyle(message.ok ? palette.ok : palette.danger)
            }
        }
        .onAppear(perform: refresh)
    }

    private func row(_ agent: HookInstaller.Agent) -> some View {
        let cli = agents[agent]
        let state = status[agent]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                StatusDot(tone: state?.installed == true ? (state?.current == true ? .ok : .warn) : .dim)
                Text(agent.displayName).font(HUDFont.label(13, bold: true)).foregroundStyle(palette.text)
                if let v = cli?.version { Text(v).font(HUDFont.mono(10)).foregroundStyle(palette.dim) }
                Spacer()
                Chip(text: label(cli, state), tone: state?.installed == true ? (state?.current == true ? .ok : .warn) : .dim)
            }
            HStack(spacing: 8) {
                Text(state.map { shortPath($0.target) } ?? "").font(HUDFont.mono(10)).foregroundStyle(palette.dim).lineLimit(1).truncationMode(.middle)
                Spacer()
                if state?.installed == true {
                    if state?.current == false {
                        Button("Update…") { show(agent, remove: false) }.buttonStyle(HUDButtonStyle(tone: .warn, compact: true))
                    }
                    Button("Remove…") { show(agent, remove: true) }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
                } else {
                    Button("Install…") { show(agent, remove: false) }
                        .buttonStyle(HUDButtonStyle(tone: cli?.installed == true ? .accent : .dim, compact: true))
                        .help(cli?.installed == true ? "Shows the change first" : "\(agent.displayName) is not installed; the hook is ready for when it is")
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func label(_ cli: HookCLI?, _ state: HookState?) -> String {
        if state?.installed == true { return state?.current == true ? "hooks in" : "hooks outdated" }
        return cli?.installed == true ? "no hooks" : "not installed"
    }

    private func shortPath(_ path: String) -> String {
        // The demo writes throwaway copies; show where the real ones live.
        if let dir = Demo.dir?.path, path.hasPrefix(dir) {
            return path.contains("claude") ? "~/.claude/settings.json" : path.contains("opencode") ? "~/.config/opencode/plugins/glance.js" : "~/.codex"
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    static func executable() -> String {
        if Demo.dir != nil { return Demo.hookExecutable }
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (CLITools.linked("glancectl", in: CLITools.folders(path: path)) ?? AppPaths.tool("glancectl"))?.path ?? "glancectl"
    }

    static func installer(_ agent: HookInstaller.Agent) -> HookInstaller {
        HookInstaller(agent: agent, executable: executable(), target: Demo.hookTarget(agent))
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Demo.dir != nil ? Demo.demoHookCLIs : HookCLI.detectAll()
            var states: [HookInstaller.Agent: HookState] = [:]
            for agent in HookInstaller.Agent.allCases {
                let i = HooksPanel.installer(agent)
                let installed = i.isInstalled()
                let current = installed && ((try? i.plan())?.allSatisfy { !$0.changed } ?? false)
                states[agent] = HookState(installed: installed, current: current, target: agent == .opencode ? i.place : i.target)
            }
            DispatchQueue.main.async {
                agents = found
                status = states
            }
        }
    }

    private func show(_ agent: HookInstaller.Agent, remove: Bool) {
        message = nil
        do {
            let changes = try HooksPanel.installer(agent).plan(remove: remove).filter(\.changed)
            if changes.isEmpty {
                message = (true, remove ? "Nothing to remove." : "Already up to date.")
                preview = nil
            } else {
                preview = Preview(agent: agent, remove: remove, changes: changes)
            }
        } catch {
            message = (false, "\(error)")
        }
    }

    private func apply(_ p: Preview) {
        do {
            try HookInstaller.apply(p.changes)
            message = (true, p.remove ? "Removed. \(p.agent.displayName) no longer reports to Glance."
                                      : "Installed. New \(p.agent.displayName) sessions show up here and on the boards.")
        } catch {
            message = (false, "\(error)")
        }
        preview = nil
        refresh()
    }
}

/// The exact edit, as a diff per file, with the buttons under it.
private struct PreviewBlock: View {
    let preview: HooksPanel.Preview
    let apply: () -> Void
    let cancel: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Caption(text: preview.remove ? "Removing from \(preview.agent.displayName)" : "Adding to \(preview.agent.displayName)")
            ForEach(preview.changes, id: \.path) { change in
                Text((change.path as NSString).lastPathComponent + (change.delete ? " (removed)" : change.before == nil ? " (new file)" : ""))
                    .font(HUDFont.mono(10).bold()).foregroundStyle(palette.text)
                ScrollView {
                    DiffText(diff: HookInstaller.diff(change.before, change.after))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(8)
                .background(SwiftUI.Color.black.opacity(0.35))
            }
            Text(preview.agent == .opencode ? "One file of Glance's own in OpenCode's plugins folder. Nothing else of OpenCode's is changed."
                                            : "Your other settings stay as they are. A backup of each file is kept next to it.")
                .font(HUDFont.label(10)).foregroundStyle(palette.dim)
            HStack {
                Button(preview.remove ? "Remove" : "Install") { apply() }
                    .buttonStyle(HUDButtonStyle(tone: preview.remove ? .warn : .ok, compact: true))
                Button("Cancel") { cancel() }.buttonStyle(HUDButtonStyle(tone: .dim, compact: true))
            }
        }
        .padding(10)
        .background(PaintedFrame(name: "sheet", tone: .accent))
    }
}

/// A unified diff with added lines in the ok colour and removed ones in danger.
struct DiffText: View {
    let diff: String
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : String(line))
                    .font(HUDFont.mono(10))
                    .foregroundStyle(line.hasPrefix("+") ? palette.ok : line.hasPrefix("-") ? palette.danger : line.hasPrefix("@") ? palette.accent2 : palette.dim)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
        }
    }
}
#endif
