import Foundation
import GlanceCockpit
import GlanceCore

/// How the engine builds a wall page by id.
public struct WallPageFactory {
    public var id: String
    public var name: String
    public var summary: String
    public var make: (ScreenEnvironment) -> WallScreen

    public init(_ id: String, name: String, summary: String, _ make: @escaping (ScreenEnvironment) -> WallScreen) {
        self.id = id
        self.name = name
        self.summary = summary
        self.make = make
    }
}

/// Every page a wall of boards can show across all of them. `split` (each
/// board its own pages) is not here: the engine makes it.
public enum WallCatalog {
    public static let all: [WallPageFactory] = [
        WallPageFactory("wall-clock", name: "Panoramic clock", summary: "Hours, minutes and seconds a board each, one seconds rail along the wall") { env in
            WallClockScreen(cockpit: env.cockpit)
        },
        WallPageFactory("wall-pulse", name: "Wall pulse", summary: "The agents' heartbeat as one monitor trace sweeping across every board") { env in
            WallPulseScreen(cockpit: env.cockpit, system: env.system)
        },
        WallPageFactory("wall-matrix", name: "Wall rain", summary: "Digital rain over the whole wall; falls between boards, spells the time on glass") { env in
            WallMatrixScreen(cockpit: env.cockpit, seed: UInt64(Date().timeIntervalSince1970))
        },
        WallPageFactory("wall-media", name: "Wall media", summary: "Pictures and videos from the media folder across the whole wall") { env in
            WallMediaScreen(directory: env.mediaDirectory ?? ExtrasServices.defaultMediaDirectory)
        },
        WallPageFactory(WallAlignScreen.pageID, name: "Align", summary: "Test card for setting the spacing between boards by eye") { _ in
            WallAlignScreen()
        },
    ]

    public static func factory(_ id: String) -> WallPageFactory? { all.first { $0.id == id } }

    /// Wall pages with sample data, for the simulator and tests.
    public static func gallery() -> [(id: String, summary: String, make: () -> WallScreen)] {
        let cockpit = CockpitStore.sample()
        let system = SampleSystemStats()
        return [
            ("wall-clock", "Panoramic clock across the wall", { WallClockScreen(cockpit: cockpit) }),
            ("wall-pulse", "Agent heartbeat sweeping across every board", {
                let s = WallPulseScreen(cockpit: cockpit, system: system)
                return WarmedPulse(s)
            }),
            ("wall-matrix", "Digital rain over the whole wall", { WallMatrixScreen(cockpit: cockpit) }),
            ("wall-media", "Sample picture across the wall", { WallMediaScreen(directory: ExtrasServices.sampleMediaDirectory) }),
            ("wall-align", "Spacing test card", { WallAlignScreen() }),
        ]
    }
}

/// The pulse with its trace already full on the first frame (the simulator
/// renders single frames).
final class WarmedPulse: WallScreen {
    let inner: WallPulseScreen
    private var warmed = false
    var id: String { inner.id }
    var title: String { inner.title }
    var framesPerSecond: Int { inner.framesPerSecond }
    init(_ inner: WallPulseScreen) { self.inner = inner }
    func arrange(_ geometry: WallGeometry) { inner.arrange(geometry); warmed = false }
    func draw(_ canvas: Canvas, _ context: RenderContext) {
        if !warmed { inner.warmUp(at: context.time); warmed = true }
        inner.draw(canvas, context)
    }
}
