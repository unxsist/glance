import Foundation
import GlanceCockpit
import GlanceCore

// Clock, vitals and the other non-cockpit pages register here.

/// Process-wide services for the extra pages that `ScreenEnvironment` does
/// not carry. The engine may replace them before building pages.
public enum ExtrasServices {
    /// Where pages remember small choices (clock face, timer length).
    public static var settings: PageSettings = DefaultsPageSettings()

    /// The media folder used when the environment has none: ~/Pictures/Glance.
    public static var defaultMediaDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Glance")
    }

    /// Sample pictures in the repository, for the simulator.
    static var sampleMediaDirectory: URL? {
        Assets.shared.root?.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/img/screens/sample-media")
    }
}

extension ScreenCatalog {
    static let extraScreens: [ScreenFactory] = [
        ScreenFactory("clock", name: "Clock", summary: "Desk clock with digital, orbital, binary and night faces; tap to change") { env in
            ClockScreen(cockpit: env.cockpit, settings: ExtrasServices.settings)
        },
        ScreenFactory("burn", name: "Burn", summary: "What the agents cost: burn gauge, last hour, tokens per second, top spenders") { env in
            BurnScreen(cockpit: env.cockpit)
        },
        ScreenFactory("vitals", name: "Vitals", summary: "This machine: per-core CPU, memory, network, battery, load, uptime") { env in
            VitalsScreen(source: env.system)
        },
        ScreenFactory("matrix", name: "Matrix", summary: "Digital rain screensaver that decodes the time and agent status") { env in
            MatrixScreen(cockpit: env.cockpit)
        },
        ScreenFactory("life", name: "Life", summary: "Conway's Game of Life in neon; tap to reseed") { _ in
            LifeScreen(seed: UInt64(Date().timeIntervalSince1970))
        },
        ScreenFactory("focus", name: "Focus", summary: "Pomodoro timer: tap to start or pause, hold to reset, swipe to set the length") { _ in
            FocusScreen(settings: ExtrasServices.settings)
        },
        ScreenFactory("media", name: "Media", summary: "Slideshow of PNG, GIF and QOI files; tap for next, hold for fit, fill or holo") { env in
            MediaScreen(directory: env.mediaDirectory ?? ExtrasServices.defaultMediaDirectory, settings: ExtrasServices.settings)
        },
        ScreenFactory("radar", name: "Agent radar", summary: "Every agent session as a blip on a sweeping radar; tap a blip to read it") { env in
            RadarScreen(cockpit: env.cockpit)
        },
        ScreenFactory("pulse", name: "Pulse", summary: "Patient-monitor traces: the agents' heartbeat, CPU load and network") { env in
            PulseScreen(cockpit: env.cockpit, system: env.system)
        },
        ScreenFactory("limits", name: "Plan limits", summary: "Claude Code and Codex plan limits: percent used, time to the reset, pace; tap for percent left") { env in
            LimitsScreen(cockpit: env.cockpit, settings: ExtrasServices.settings)
        },
        ScreenFactory("pet", name: "Pet", summary: "A small character that is the face of your agents: works, sleeps, celebrates, and knocks when one needs you; tap to answer") { env in
            PetScreen(environment: env)
        },
        ScreenFactory("overhead", name: "Overhead", summary: "The aircraft in the sky around you: who, from where to where, how high, where to look; off until you set a location") { _ in
            OverheadScreen(source: ExtrasServices.overhead)
        },
    ]
    static let extraDefaultPages: [String] = ["clock", "radar", "burn", "vitals", "pulse"]
}

extension ScreensGallery {
    static let extrasGallery: [Gallery.Entry] = {
        let cockpit = CockpitStore.sample()
        func clock(_ face: ClockFace) -> Screen {
            ClockScreen(cockpit: cockpit, settings: MemoryPageSettings(), face: face)
        }
        // The simulator's wall clock starts here (see glance-sim).
        let simStart = Date(timeIntervalSince1970: 1_796_646_480)
        func focus(_ setup: (inout FocusTimer) -> Void) -> Screen {
            let screen = FocusScreen(settings: MemoryPageSettings())
            var timer = FocusTimer(minutes: 25)
            timer.restore(completed: 3)
            setup(&timer)
            screen.preset(timer)
            return screen
        }
        func media(_ index: Int, _ fit: MediaFit) -> Screen {
            let screen = MediaScreen(directory: ExtrasServices.sampleMediaDirectory, settings: MemoryPageSettings())
            screen.preset(index: index, fit: fit)
            return screen
        }
        return [
            Gallery.Entry("clock", "Clock, digital face: big time, seconds rail, agent summary") { clock(.digital) },
            Gallery.Entry("clock-orbital", "Clock, orbital face: hours, minutes and seconds as orbits") { clock(.orbital) },
            Gallery.Entry("clock-binary", "Clock, binary (BCD) face") { clock(.binary) },
            Gallery.Entry("clock-night", "Clock, dim night face that drifts once a minute") { clock(.night) },
            Gallery.Entry("burn", "Burn: cost gauge, last hour, tokens per second, top spenders") { BurnScreen(cockpit: cockpit) },
            Gallery.Entry("burn-idle", "Burn with nothing spent yet") { BurnScreen(cockpit: CockpitStore()) },
            Gallery.Entry("vitals", "Vitals of the host with sample data") {
                let screen = VitalsScreen(source: SampleSystemStats())
                screen.warmUp(40)
                return screen
            },
            Gallery.Entry("matrix", "Digital rain; the middle row decodes the time and agent status") { MatrixScreen(cockpit: cockpit) },
            Gallery.Entry("focus", "Focus timer, ready") { focus { _ in } },
            Gallery.Entry("focus-running", "Focus timer, 17 minutes to go") { focus { $0.tap(at: simStart.addingTimeInterval(-(8 * 60 + 23))) } },
            Gallery.Entry("focus-paused", "Focus timer, paused") {
                focus {
                    $0.tap(at: simStart.addingTimeInterval(-600))
                    $0.tap(at: simStart.addingTimeInterval(-60))
                }
            },
            Gallery.Entry("focus-done", "Focus timer, finished a minute ago") { focus { $0.tap(at: simStart.addingTimeInterval(-25 * 60 - 83)) } },
            Gallery.Entry("media", "Media, a picture fitted inside the frame") { media(0, .fit) },
            Gallery.Entry("media-fill", "Media, a picture filling the screen") { media(0, .fill) },
            Gallery.Entry("media-holo", "Media, posterised holo look (cheap on the link)") { media(0, .holo) },
            Gallery.Entry("media-gif", "Media, an animated GIF") { media(1, .fit) },
            Gallery.Entry("media-noise", "Media, a worst-case noisy picture, filled") { media(2, .fill) },
            Gallery.Entry("media-noise-holo", "Media, the same noisy picture in holo") { media(2, .holo) },
            Gallery.Entry("media-empty", "Media with an empty folder") {
                MediaScreen(directory: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures/Glance-empty-sample"), settings: MemoryPageSettings())
            },
            Gallery.Entry("radar", "Agent radar with the sample sessions") { RadarScreen(cockpit: cockpit) },
            Gallery.Entry("radar-empty", "Agent radar with no sessions") { RadarScreen(cockpit: CockpitStore()) },
            Gallery.Entry("pulse", "Pulse monitor: agent heartbeat, CPU, network") {
                let screen = PulseScreen(cockpit: cockpit, system: SampleSystemStats())
                screen.warmUp(at: 1)
                return screen
            },
            Gallery.Entry("pulse-flat", "Pulse monitor with no agents running") {
                let screen = PulseScreen(cockpit: CockpitStore(), system: SampleSystemStats())
                screen.warmUp(at: 1)
                return screen
            },
            Gallery.Entry("life", "Game of Life, cells coloured by age") {
                let screen = LifeScreen()
                screen.warmUp(90)
                return screen
            },
        ] + limitsGallery + petGallery + overheadGallery
    }()
}
