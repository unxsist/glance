#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCockpit
import GlanceCore
import SwiftUI

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}

@main
enum Entry {
    static func main() {
        if runDoctorIfRequested() { return }
        GlanceApp.main()
    }
}

struct GlanceApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Glance Studio", id: "studio") {
            StudioView(model: model)
        }
        .defaultSize(width: 780, height: 500)
    }
}
#else
import Foundation
import GlanceCockpit
import GlanceCore

enum AppInfo {
    static let version = "dev"
}

@main
enum Entry {
    static func main() {
        if runDoctorIfRequested() { return }
        print("Glance is a macOS app. On this host only `Glance --doctor` and `swift test` work.")
    }
}
#endif

/// `Glance --doctor` prints what the app can see and exits, so problems can be
/// reported as text instead of screenshots.
func runDoctorIfRequested() -> Bool {
    guard CommandLine.arguments.contains("--doctor") else { return false }
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let snapshot = await Snapshot.capture()
        print(Doctor.report(snapshot, version: AppInfo.version))
        done.signal()
    }
    done.wait()
    return true
}
