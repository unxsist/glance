import Foundation
import GlanceCockpit
import GlanceCore

// The agent cockpit pages register here. The screens live in `Cockpit/`.

extension ScreenCatalog {
    static let cockpitScreens: [ScreenFactory] = [
        ScreenFactory("cockpit", name: "Agent cockpit",
                      summary: "Every OpenCode, Claude Code and Codex session at a glance; answer permissions and questions, reply, stop") { env in
            CockpitScreen(environment: env)
        },
        ScreenFactory("launch", name: "Agent launcher",
                      summary: "Start agents from the presets in presets.json") { env in
            LauncherScreen(environment: env)
        },
    ]
    static let cockpitDefaultPages: [String] = ["cockpit", "launch"]
}

extension ScreensGallery {
    static let cockpitGallery: [Gallery.Entry] = CockpitSamples.entries + AgentSamples.entries + T3Samples.entries
}
