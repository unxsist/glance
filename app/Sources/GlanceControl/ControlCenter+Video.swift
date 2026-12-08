import Foundation
import GlanceCore

/// Video through the control API, and screenshots of what a virtual board
/// really shows. See docs/control-api.md ("Video").
///
///   POST   /v1/boards/{board}/video/frame?w=W&h=H&format=rgb24|rgba[&focus=1]
///          body: raw pixels, row by row. Shows the frame on the canvas page
///          (switching to it with focus=1). Replies {"visible", "linkFPS",
///          "frames"}: a client pauses while not visible and need not send
///          faster than linkFPS, the frames per second the link can carry.
///   GET    /v1/boards/{board}/video      the same status, without a frame
///   DELETE /v1/boards/{board}/video      stop: the canvas shows its drawing again
///   GET    /v1/boards/{board}/screenshot?from=board
///          the board's own pixels (virtual boards): what the link delivered
extension ControlCenter {
    /// Handles the routes above; nil for any other request.
    public func handleMedia(_ request: HTTPRequest) -> HTTPResponse? {
        let s = request.segments
        guard s.count >= 4, s[0] == "v1", s[1] == "boards" else { return nil }
        do {
            switch (request.method, s.count, s[3]) {
            case ("POST", 5, "video") where s[4] == "frame":
                return .json(try videoFrame(board: s[2], request))
            case ("GET", 4, "video"):
                let board = try resolveBoard(s[2])
                return .json(videoStatus(board))
            case ("DELETE", 4, "video"):
                let board = try resolveBoard(s[2])
                try onBoard(board) { _, screens in screens.canvasScreen.stopVideo() }
                return .json(["board": .string(board), "stopped": true])
            case ("GET", 4, "screenshot") where request.query["from"] == "board":
                let board = try resolveBoard(s[2])
                guard let hub = hub as? ControlHubLink, let pixels = hub.boardPixels(board) else {
                    throw ControlError(404, "board \"\(board)\" cannot report its own pixels (only virtual boards can)")
                }
                let scale = max(1, min(4, Int(request.query["scale"] ?? "1") ?? 1))
                let image = scale == 1 ? pixels : pixels.scaled(width: pixels.width * scale, height: pixels.height * scale)
                return HTTPResponse(status: 200, headers: [("Content-Type", "image/png")], body: PNG.encode(image))
            default:
                return nil
            }
        } catch let error as ControlError {
            return .error(error.status, error.message, extra: error.extra)
        } catch {
            return .error(500, "\(error)")
        }
    }

    private func videoFrame(board hint: String, _ r: HTTPRequest) throws -> JSONValue {
        let board = try resolveBoard(hint)
        guard let w = Int(r.query["w"] ?? ""), let h = Int(r.query["h"] ?? ""), w > 0, h > 0, w <= 1920, h <= 1920 else {
            throw ControlError(400, "w and h (1...1920) are required")
        }
        let format = r.query["format"] ?? "rgb24"
        let bytesPerPixel = format == "rgba" ? 4 : format == "rgb24" ? 3 : 0
        guard bytesPerPixel > 0 else { throw ControlError(400, "format is rgb24 or rgba") }
        guard r.body.count == w * h * bytesPerPixel else {
            throw ControlError(400, "expected \(w * h * bytesPerPixel) bytes for \(w)x\(h) \(format), got \(r.body.count)")
        }
        var px = [UInt32](repeating: 0xFF, count: w * h)
        r.body.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0..<(w * h) {
                let o = i * bytesPerPixel
                px[i] = UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | 0xFF
            }
        }
        let frame = Bitmap(width: w, height: h, pixels: px)
        let focus = r.query["focus"] == "1" ? AgentCanvasScreen.screenID : nil
        try onBoard(board, focus: focus) { _, screens in screens.canvasScreen.showVideoFrame(frame) }
        return videoStatus(board)
    }

    private func videoStatus(_ board: String) -> JSONValue {
        let visible = hub.withDeck(board) { $0.current?.id == AgentCanvasScreen.screenID } ?? false
        let fps = (hub as? ControlHubLink)?.linkFramesPerSecond(board)
        return .object([
            ("board", .string(board)), ("visible", .bool(visible)),
            ("linkFPS", fps.map { JSONValue($0) }), ("frames", JSONValue(screens(for: board).canvasScreen.videoFrames)),
        ])
    }
}
