import Foundation

/// `Glance --doctor [--doctor-out DIR]`: the self-test, without starting the UI.
func runDoctor(_ args: [String]) -> Int32 {
    var out: URL?
    if let i = args.firstIndex(of: "--doctor-out"), i + 1 < args.count { out = URL(fileURLWithPath: args[i + 1]) }
    let test = SelfTest(outDir: out)
    test.live = args.contains("--doctor-live")
    test.extraPages = [ScreenMirror.factory]
    return test.run()
}

let usage = """
    Glance: desk screens for your Mac and your agents.

      Glance                     run the app (menu bar and studio)
      Glance --doctor            self-test: versions, assets, ports, OpenCode, engine
             [--doctor-out DIR]  where the self-test saves its board screenshot
             [--doctor-live]     also try volume, mute, opening an app and a key press
                                 (each put back), and Wi-Fi discovery on every interface
      Glance --demo              sample agents and virtual boards, throwaway config
      Glance --studio [TAB]      open the studio at launch (boards, wall, wifi, agents, make, deck,
                                 widgets, flash, access, settings)
      Glance --version
    """

#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--doctor") { exit(runDoctor(args)) }
        if args.contains("--version") {
            print("Glance \(AppInfo.version) (build \(AppInfo.build))")
            exit(0)
        }
        if args.contains("--help") || args.contains("-h") {
            print(usage)
            exit(0)
        }
        AppDelegate.launch = LaunchOptions.parse(args)
        GlanceApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    nonisolated(unsafe) static var launch = LaunchOptions()

    @MainActor lazy var model: AppModel = {
        LogFile.shared.open()
        LogFile.shared.echo = AppDelegate.launch.capture
        LogFile.shared.write("Glance \(AppInfo.version) (build \(AppInfo.build)) starting\(AppDelegate.launch.demo ? " in demo mode" : "")")
        HUDFont.register()
        ScreenMirror.source = ScreenCapture.shared
        ImageDecoders.register()
        return AppModel(launch: AppDelegate.launch)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { _ = model }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model.stop() }
    }
}

struct GlanceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel()
                .environmentObject(delegate.model)
                .environment(\.palette, delegate.model.palette)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

        Window("Glance Studio", id: StudioWindow.id) {
            StudioView()
                .environmentObject(delegate.model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .defaultLaunchBehavior(.suppressed)
    }
}
#else
@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--doctor") { exit(runDoctor(args)) }
        print("Glance is a macOS app. On this host only `Glance --doctor` works.\n")
        print(usage)
    }
}
#endif
