import Foundation
import GlanceCockpit
import GlanceCore

/// The shared services a screen may need. One environment is created by the
/// engine and handed to every screen it builds.
public struct ScreenEnvironment {
    /// Live OpenCode state and control actions.
    public var cockpit: CockpitStore
    /// CPU, memory, network and battery of the machine running Glance.
    public var system: SystemStatsSource
    /// Folder of images and GIFs for the media player, if configured.
    public var mediaDirectory: URL?
    /// Asks the host machine to open a URL (e.g. an `opencode://` deep link
    /// to bring a session to the front). Nil where there is no desktop.
    public var openURL: ((URL) -> Void)?
    /// Shows a page (by id) on this board, or on another board when the
    /// second argument names one (name or id). Set per board by the engine;
    /// nil where there are no boards (the simulator). Used by deck keys.
    public var showPage: (@Sendable (String, String?) -> Bool)?

    public init(
        cockpit: CockpitStore, system: SystemStatsSource,
        mediaDirectory: URL? = nil, openURL: ((URL) -> Void)? = nil
    ) {
        self.cockpit = cockpit
        self.system = system
        self.mediaDirectory = mediaDirectory
        self.openURL = openURL
    }

    /// Deterministic fake data for the simulator, screenshots and tests.
    public static func sample() -> ScreenEnvironment {
        ScreenEnvironment(cockpit: CockpitStore.sample(), system: SampleSystemStats())
    }
}

/// How the engine builds a page by id.
public struct ScreenFactory {
    /// Stable id used in board configuration, e.g. `"cockpit"`.
    public var id: String
    /// Name shown when choosing pages, e.g. `"Agent cockpit"`.
    public var name: String
    public var summary: String
    public var make: (ScreenEnvironment) -> Screen

    public init(_ id: String, name: String, summary: String, _ make: @escaping (ScreenEnvironment) -> Screen) {
        self.id = id
        self.name = name
        self.summary = summary
        self.make = make
    }
}

/// Every page a board can be configured to show. Each feature area keeps its
/// own list in its own file; they are joined here.
public enum ScreenCatalog {
    public static var all: [ScreenFactory] { cockpitScreens + extraScreens + deskScreens + printerScreens }

    public static func factory(_ id: String) -> ScreenFactory? {
        all.first { $0.id == id }
    }

    /// The pages a new board starts with, in order.
    public static var defaultPageIDs: [String] { cockpitDefaultPages + deskDefaultPages + extraDefaultPages }
}

/// Gallery entries (screens with sample data) for the simulator.
public enum ScreensGallery {
    public static var all: [Gallery.Entry] { cockpitGallery + extrasGallery + deskGallery + printerGallery }
}
