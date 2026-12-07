#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import GlanceCore
import GlanceRuntime
import SwiftUI

/// `--capture DIR` (with `--demo`): walks through the studio's tabs and the
/// menu bar panel for CI. At each step it saves AppKit's own rendering of
/// the window as DIR/<step>.png, then writes DIR/<step>.ready and waits for
/// DIR/<step>.ack, which `.github/scripts/capture.sh` writes after taking a
/// real screenshot. Without the script the wait times out and it goes on.
@MainActor
final class CaptureRun {
    let model: AppModel
    let dir: URL

    init(model: AppModel, dir: URL) {
        self.model = model
        self.dir = dir
    }

    func start() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task { await run() }
    }

    private func run() async {
        log("capture: waiting for the studio")
        await sleep(4)
        guard let window = StudioWindow.window else {
            log("capture: no studio window; windows are \(NSApp.windows.map { "\($0.className) '\($0.title)'" })")
            NSApp.terminate(nil)
            return
        }
        window.setContentSize(NSSize(width: 1360, height: 860))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        await sleep(1.5)

        for tab in StudioTab.allCases {
            model.tab = tab
            await sleep(tab == .widgets ? 4 : 2.2)
            await step("studio-\(tab.rawValue)", window: window)
        }

        // A touch on the mirror goes through the same path as the panel:
        // swipe the first board and show the boards tab again.
        if let board = model.liveBoards.first {
            model.tab = .boards
            model.selectedBoard = model.liveBoards.dropFirst().first?.id ?? board.id
            model.engine.showPage(board.id, page: "radar")
            await sleep(2.5)
            await step("studio-boards-2", window: window)
        }

        // Theme follows the global setting.
        model.setTheme("amber")
        model.tab = .agents
        await sleep(2.5)
        await step("studio-agents-amber", window: window)
        model.setTheme("neon")
        model.tab = .boards
        await sleep(1)

        await openMenuBarPanel()
        await sleep(2)
        let panel = NSApp.windows.first { $0.isVisible && $0 !== window && $0.className.contains("MenuBarExtra") }
            ?? NSApp.windows.first { $0.isVisible && $0 !== window && !$0.className.contains("StatusBar") && $0.frame.width < 500 }
        log("capture: windows \(NSApp.windows.map { "\($0.className) visible=\($0.isVisible) \(Int($0.frame.width))x\(Int($0.frame.height))" })")
        await step("menubar", window: panel)

        log("capture: done")
        await sleep(0.5)
        NSApp.terminate(nil)
    }

    /// Clicks the status item, as a user would.
    private func openMenuBarPanel() async {
        for w in NSApp.windows where w.className.contains("StatusBarWindow") {
            if let button = findButton(in: w.contentView) {
                log("capture: clicking the status item")
                button.performClick(nil)
                return
            }
        }
        log("capture: status item button not found")
    }

    private func findButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let b = view as? NSButton { return b }
        for sub in view.subviews { if let b = findButton(in: sub) { return b } }
        return nil
    }

    private func step(_ name: String, window: NSWindow?) async {
        if let window, let view = window.contentView {
            let url = dir.appendingPathComponent("\(name).png")
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    try? data.write(to: url)
                    log("capture: \(name).png \(rep.pixelsWide)x\(rep.pixelsHigh)")
                }
            }
        } else {
            log("capture: \(name): no window")
        }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("\(name).ready").path, contents: nil)
        let ack = dir.appendingPathComponent("\(name).ack").path
        for _ in 0..<60 where !FileManager.default.fileExists(atPath: ack) { await sleep(0.2) }
    }

    private func sleep(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func log(_ s: String) { LogFile.shared.write(s) }
}
#endif
