#if canImport(AppKit) && canImport(AVFoundation)
import AppKit
import AVFoundation
import GlanceControl
import GlanceCore
import GlanceRuntime
import GlanceScreens

/// How a picture goes to a board: full colour (sent as JPEG to boards whose
/// firmware decodes it, about 10 KB) or holo, posterised into the theme's
/// five colours, which travels exactly and costs even less.
enum MediaLook: String, CaseIterable, Identifiable {
    case colour, holo
    var id: String { rawValue }
}

/// What a board was sent by dropping a file on it.
struct SentMedia: Equatable {
    var name: String
    var video: Bool
    var look: MediaLook
    /// A video still playing.
    var playing: Bool
    var error: String?
}

/// Shows a dropped picture or video on a board's canvas page, through the
/// same control API calls `glancectl image` and `glancectl play` make, in
/// process. Video is decoded with AVFoundation (no ffmpeg needed on a Mac)
/// and paced to what the board's link carries.
@MainActor
enum MediaSender {
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]
    private static var players: [String: VideoPlayback] = [:]

    static func canSend(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return videoExtensions.contains(ext) || ImageDecoders.extensions.contains(ext) || ["png", "gif", "qoi"].contains(ext)
    }

    static func send(_ url: URL, to board: BoardSnapshot, look: MediaLook, model: AppModel) {
        stop(board.id, model: model)
        let ext = url.pathExtension.lowercased()
        let theme = GlanceConfig.theme(named: board.themeName)
        if videoExtensions.contains(ext) {
            let playback = VideoPlayback(url: url, board: board.id, control: model.engine.control) { [weak model] error in
                MainActor.assumeIsolated {
                    model?.sent[board.id]?.playing = false
                    if let error { model?.sent[board.id]?.error = error }
                    players[board.id] = nil
                }
            }
            players[board.id] = playback
            model.sent[board.id] = SentMedia(name: url.lastPathComponent, video: true, look: .colour, playing: true)
            playback.start()
            return
        }
        let control = model.engine.control!
        let id = board.id
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try showPicture(url, board: id, look: look, theme: theme, control: control) }
            DispatchQueue.main.async {
                var sent = SentMedia(name: url.lastPathComponent, video: false, look: look, playing: false)
                if case .failure(let error) = result { sent.error = "\(error)" }
                model.sent[id] = sent
            }
        }
    }

    /// Stops a video and gives the canvas back to drawings.
    static func stop(_ board: String, model: AppModel) {
        players[board]?.cancel()
        players[board] = nil
        _ = model.engine.control.handleMedia(HTTPRequest(method: "DELETE", path: "/v1/boards/\(board)/video"))
        model.sent[board] = nil
    }

    /// Decodes, crops to the screen's 4:3 and shows it. Off the main thread.
    nonisolated static func showPicture(_ url: URL, board: String, look: MediaLook, theme: Theme, control: ControlCenter) throws {
        let image = try MediaLoader.decode(url).frames.first.unwrap()
        let screen = filled(image, width: Display.width, height: Display.height)
        _ = control.handleMedia(HTTPRequest(method: "DELETE", path: "/v1/boards/\(board)/video"))
        switch look {
        case .colour:
            let reply = control.handleMedia(frameRequest(screen, board: board))
            if let reply, reply.status >= 300 { throw SendError(String(decoding: reply.body, as: UTF8.self)) }
        case .holo:
            let holo = Poster.holo(screen, theme: theme)
            _ = try control.image(.object(["target": "canvas", "board": .string(board), "focus": true, "fit": "cover",
                                           "png": .string(PNG.encode(holo).base64EncodedString())]))
        }
    }

    /// A frame for `POST /v1/boards/{board}/video/frame`: marked as a photo,
    /// so it travels as JPEG where the board decodes it.
    nonisolated static func frameRequest(_ frame: Bitmap, board: String) -> HTTPRequest {
        var bytes = [UInt8](repeating: 0, count: frame.width * frame.height * 4)
        for (i, p) in frame.pixels.enumerated() {
            bytes[i * 4] = UInt8(p >> 24 & 0xFF)
            bytes[i * 4 + 1] = UInt8(p >> 16 & 0xFF)
            bytes[i * 4 + 2] = UInt8(p >> 8 & 0xFF)
            bytes[i * 4 + 3] = 0xFF
        }
        return HTTPRequest(method: "POST", path: "/v1/boards/\(board)/video/frame",
                           query: ["w": "\(frame.width)", "h": "\(frame.height)", "format": "rgba", "focus": "1"], body: Data(bytes))
    }

    /// Scales to cover `width` x `height`, cropping the middle.
    nonisolated static func filled(_ image: Bitmap, width: Int, height: Int) -> Bitmap {
        let scale = max(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let cw = min(image.width, Int((Double(width) / scale).rounded()))
        let ch = min(image.height, Int((Double(height) / scale).rounded()))
        let crop = image.cropped(Rect((image.width - cw) / 2, (image.height - ch) / 2, cw, ch))
        return crop.scaled(width: width, height: height)
    }

    struct SendError: Error, CustomStringConvertible {
        var description: String
        init(_ d: String) { description = d }
    }
}

private extension Optional {
    func unwrap() throws -> Wrapped {
        guard let self else { throw MediaError.unreadable }
        return self
    }
}

/// Plays one video file on a board's canvas page: AVFoundation decodes,
/// frames go out at the video's own times, no faster than the link's frame
/// rate, and playback ends when someone swipes the board away.
final class VideoPlayback: @unchecked Sendable {
    let url: URL
    let board: String
    let control: ControlCenter
    private let finished: (String?) -> Void
    private let lock = NSLock()
    private var cancelled = false

    init(url: URL, board: String, control: ControlCenter, finished: @escaping (String?) -> Void) {
        self.url = url
        self.board = board
        self.control = control
        self.finished = finished
    }

    func start() {
        Thread.detachNewThread { [self] in
            let error = run()
            finished(error)
        }
    }

    func cancel() { lock.withLock { cancelled = true } }
    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// Decodes and sends; returns why it stopped early, if it did.
    func run() -> String? {
        let asset = AVURLAsset(url: url)
        let tracks = (try? waitFor { try await asset.loadTracks(withMediaType: .video) }) ?? []
        guard let track = tracks.first else { return "no video track in \(url.lastPathComponent)" }
        guard let reader = try? AVAssetReader(asset: asset) else { return "cannot read \(url.lastPathComponent)" }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { return reader.error?.localizedDescription ?? "cannot decode" }
        let start = Date()
        var lastSent = -1.0
        var linkFPS = 10.0
        var sent = 0
        while !isCancelled, let sample = output.copyNextSampleBuffer() {
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            // Drop frames the link could not carry anyway.
            if lastSent >= 0, t - lastSent < 1 / max(1, linkFPS) { continue }
            guard let pixels = CMSampleBufferGetImageBuffer(sample), let frame = VideoPlayback.bitmap(pixels) else { continue }
            let wait = t - Date().timeIntervalSince(start)
            if wait > 0 { Thread.sleep(forTimeInterval: min(wait, 1)) }
            guard let reply = control.handleMedia(MediaSender.frameRequest(frame, board: board)), reply.status < 300 else {
                return "the board refused the video"
            }
            lastSent = t
            sent += 1
            if let status = try? JSONValue.parse(reply.body) {
                if let fps = status["linkFPS"]?.double, fps > 0 { linkFPS = fps }
                // Swiped away: stop, as glancectl play pauses.
                if sent > 3, status["visible"]?.bool == false { return nil }
            }
        }
        if reader.status == .failed { return reader.error?.localizedDescription }
        return nil
    }

    /// A decoded frame, fitted into the screen with black bars.
    static func bitmap(_ buffer: CVPixelBuffer) -> Bitmap? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), w > 0, h > 0,
              let source = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
              let image = source.makeImage() else { return nil }
        let W = Display.width, H = Display.height
        var bytes = [UInt8](repeating: 0, count: W * H * 4)
        let scale = min(Double(W) / Double(w), Double(H) / Double(h))
        let dw = Double(w) * scale, dh = Double(h) * scale
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: (Double(W) - dw) / 2, y: (Double(H) - dh) / 2, width: dw, height: dh))
            return true
        }
        guard drawn else { return nil }
        var pixels = [UInt32](repeating: 0, count: W * H)
        for i in 0..<(W * H) {
            pixels[i] = UInt32(bytes[i * 4]) << 24 | UInt32(bytes[i * 4 + 1]) << 16 | UInt32(bytes[i * 4 + 2]) << 8 | 0xFF
        }
        return Bitmap(width: W, height: H, pixels: pixels)
    }

    /// Runs async AVFoundation loading from this thread.
    private func waitFor<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<T, Error> = .failure(MediaError.unreadable)
        Task.detached {
            do { result = .success(try await body()) } catch { result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try result.get()
    }
}
#endif
