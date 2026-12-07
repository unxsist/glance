#if canImport(AppKit) && canImport(ScreenCaptureKit)
import AppKit
import CoreMedia
import GlanceCore
import ScreenCaptureKit

/// ScreenCaptureKit behind the screen mirror page. Capture runs only while
/// some board draws the page: `latest()` starts it, and a timer stops it a
/// few seconds after the last draw. Frames arrive already scaled to 320x240
/// by the window server, so the CPU only repacks pixels.
final class ScreenCapture: NSObject, MirrorSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let shared = ScreenCapture()

    private enum State {
        case idle
        case starting
        case running
        case failed(String)
    }

    private let lock = NSLock()
    private var state: State = .idle
    private var frame: Bitmap?
    private var lastRequest = Date.distantPast
    private var permission: (allowed: Bool, checked: Date) = (false, .distantPast)
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "glance.mirror.capture")
    private var timer: DispatchSourceTimer?
    private var failures = 0

    override init() {
        super.init()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.housekeep() }
        t.resume()
        timer = t
        ScreenMirror.onSettingsChange = { [weak self] _ in self?.restart() }
    }

    // MARK: MirrorSource

    func latest() -> MirrorFrame {
        lock.lock()
        defer { lock.unlock() }
        lastRequest = Date()
        if Date().timeIntervalSince(permission.checked) > 2 {
            permission = (CGPreflightScreenCaptureAccess(), Date())
        }
        guard permission.allowed else { return .needsPermission }
        switch state {
        case .idle:
            state = .starting
            queue.async { [weak self] in self?.start() }
            return frame.map { .frame($0) } ?? .starting
        case .starting:
            return frame.map { .frame($0) } ?? .starting
        case .running:
            return frame.map { .frame($0) } ?? .starting
        case .failed(let why):
            return .failed(why)
        }
    }

    /// Whether the page is being captured right now (for the studio).
    var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .running = state { return true }
        return false
    }

    /// Asks for the permission (the system shows its prompt once) and opens
    /// the pane where it is granted.
    static func requestPermission() {
        if !CGRequestScreenCaptureAccess() {
            openSettings()
        }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    // MARK: Capture

    private func start() {
        let settings = ScreenMirror.settings
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let display = content.displays.first { $0.displayID == settings.display } ?? content.displays.first { $0.displayID == CGMainDisplayID() } ?? content.displays.first
                guard let display else { throw CaptureError("no display to capture") }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                let w = Double(display.width), h = Double(display.height)
                config.sourceRect = CGRect(x: settings.x * w, y: settings.y * h, width: settings.w * w, height: settings.h * h)
                config.width = Display.width
                config.height = Display.height
                config.scalesToFit = true
                config.preservesAspectRatio = true
                config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, settings.fps)))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.queueDepth = 3
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                try await stream.startCapture()
                started(stream)
                LogFile.shared.write("mirror: capturing display \(display.displayID) region \(config.sourceRect) at \(settings.fps) fps")
            } catch {
                failed(error)
                LogFile.shared.write("mirror: capture failed: \(error)")
            }
        }
    }

    private func started(_ s: SCStream) {
        lock.lock()
        stream = s
        state = .running
        failures = 0
        lock.unlock()
    }

    private func failed(_ error: Error) {
        lock.lock()
        failures += 1
        state = .failed(describe(error))
        lock.unlock()
    }

    private func stop() {
        lock.lock()
        let s = stream
        stream = nil
        state = .idle
        lock.unlock()
        guard let s else { return }
        Task { try? await s.stopCapture() }
        LogFile.shared.write("mirror: capture stopped")
    }

    private func restart() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let wasActive: Bool
            switch self.state {
            case .running, .starting: wasActive = true
            case .failed: wasActive = false; self.state = .idle
            case .idle: wasActive = false
            }
            self.frame = nil
            self.lock.unlock()
            if wasActive { self.stop() }
        }
    }

    private func housekeep() {
        lock.lock()
        let idle = Date().timeIntervalSince(lastRequest) > 4
        var shouldStop = false
        switch state {
        case .running, .starting: shouldStop = idle
        case .failed:
            // Try again after a while (the user may have fixed the cause).
            if idle || failures < 5 { state = .idle }
        case .idle: break
        }
        lock.unlock()
        if shouldStop { stop() }
    }

    private func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.userDeclined.rawValue {
            return "Screen recording was declined. Allow Glance in System Settings > Privacy & Security."
        }
        return error.localizedDescription
    }

    struct CaptureError: LocalizedError {
        var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    // MARK: SCStreamOutput, SCStreamDelegate

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, let buffer = sampleBuffer.imageBuffer else { return }
        // Idle frames (nothing changed) carry no pixels worth repacking.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw), status != .complete {
            return
        }
        guard let bitmap = ScreenCapture.bitmap(from: buffer) else { return }
        lock.lock()
        frame = bitmap
        lock.unlock()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        self.stream = nil
        failures += 1
        state = .failed(describe(error))
        lock.unlock()
        LogFile.shared.write("mirror: stream stopped: \(error)")
    }

    /// BGRA pixels into a 320x240 bitmap, centred when the region's aspect
    /// ratio left bars.
    static func bitmap(from buffer: CVPixelBuffer) -> Bitmap? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = min(CVPixelBufferGetWidth(buffer), Display.width), h = min(CVPixelBufferGetHeight(buffer), Display.height)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let out = Bitmap(width: Display.width, height: Display.height, fill: GlanceCore.Color.black)
        let ox = (Display.width - w) / 2, oy = (Display.height - h) / 2
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        out.pixels.withUnsafeMutableBufferPointer { px in
            for y in 0..<h {
                let row = bytes + y * stride
                let dst = (y + oy) * Display.width + ox
                for x in 0..<w {
                    let p = row + x * 4
                    px[dst + x] = UInt32(p[2]) << 24 | UInt32(p[1]) << 16 | UInt32(p[0]) << 8 | 0xFF
                }
            }
        }
        return out
    }
}
#endif
