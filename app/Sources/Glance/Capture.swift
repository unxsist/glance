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

        // A photo dropped on a board, in full colour.
        if let photo = AppPaths.demoPhoto, let board = model.liveBoards.first {
            model.tab = .boards
            model.selectedBoard = board.id
            MediaSender.send(photo, to: board, look: .colour, model: model)
            await sleep(3)
            await step("studio-boards-picture", window: window)
            MediaSender.stop(board.id, model: model)
        }

        // The wall spanning a page, then arranging by tapping.
        model.tab = .wall
        model.engine.showWallPage("wall-pulse")
        await sleep(3)
        await step("studio-wall-span", window: window)
        if let wall = model.wall {
            model.engine.arrangeWall(boards: wall.boards.map(\.id))
            await sleep(2.5)
            await step("studio-wall-arrange", window: window)
            model.engine.cancelArranging()
        }
        model.engine.showWallPage("split")

        // A page made by an agent, waiting for approval.
        model.tab = .make
        for _ in 0..<60 where !model.makeJobs.contains(where: { $0.status == .ready }) { await sleep(0.5) }
        await sleep(2.5)
        await step("studio-make-ready", window: window)

        // Editing a key of the deck.
        model.tab = .deck
        model.deck.page = 0
        model.deck.slot = 5
        await sleep(2.2)
        await step("studio-deck-edit", window: window)

        // A preview firmware chosen, with what that means, when the build
        // has one next to stable.
        if AppPaths.firmwareChannels.contains(.preview) {
            model.tab = .flash
            model.flashChannel = .preview
            await sleep(1.5)
            await step("studio-flash-preview", window: window)
            model.flashChannel = .stable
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
        if let panel = menuBarPanel(besides: window) {
            await step("menubar", window: panel)
        } else {
            // The status item did not open its window (a click from inside
            // the process may not reach SwiftUI's tracking). Render the same
            // panel offscreen instead, so the docs still show it.
            log("capture: windows \(NSApp.windows.map { "\($0.className) visible=\($0.isVisible) \(Int($0.frame.width))x\(Int($0.frame.height))" })")
            log("capture: menu bar panel did not open; rendering it offscreen")
            await renderPanelOffscreen()
        }

        log("capture: done")
        await sleep(0.5)
        NSApp.terminate(nil)
    }

    private func menuBarPanel(besides studio: NSWindow) -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0 !== studio && $0.className.contains("MenuBarExtra") }
            ?? NSApp.windows.first { $0.isVisible && $0 !== studio && !$0.className.contains("StatusBar") && $0.frame.width < 600 && $0.frame.height > 100 }
    }

    /// Clicks the status item, as a user would: first a real mouse down and
    /// up delivered to its window, then `performClick` if that did nothing.
    private func openMenuBarPanel() async {
        guard let w = NSApp.windows.first(where: { $0.className.contains("StatusBarWindow") }),
              let button = findButton(in: w.contentView) else {
            log("capture: status item button not found")
            return
        }
        log("capture: clicking the status item")
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        await sleep(1.5)
        if menuBarPanel(besides: StudioWindow.window ?? w) == nil {
            log("capture: posted click did not open the panel; trying performClick")
            button.performClick(nil)
        }
    }

    /// The menu bar panel drawn by AppKit in an offscreen window.
    private func renderPanelOffscreen() async {
        let root = MenuPanel()
            .environmentObject(model)
            .environment(\.palette, model.palette)
        let host = NSHostingView(rootView: root)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: max(size.width, 360), height: max(size.height, 200)),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        await sleep(1)
        await step("menubar", window: window)
        window.orderOut(nil)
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
