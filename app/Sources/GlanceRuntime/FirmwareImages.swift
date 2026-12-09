import Foundation
import GlanceCore
import GlanceProtocol
import GlanceSerial

/// The firmware images a build carries, laid out as `docs/flash/` is (the
/// Mac app's `Resources/Firmware/` and the desktop app's `$GLANCE_FIRMWARE`
/// are copies of it):
///
///     <folder>/glance-esp32-2432s024.bin             stable, ESP32-2432S024 (2.4")
///     <folder>/manifest.json
///     <folder>/2432s028/glance-esp32-2432s028.bin    stable, ESP32-2432S028 (2.8")
///     <folder>/2432s028/manifest.json
///     <folder>/preview/...                           a preview channel, the same way, when there is one
///
/// Each image is the merged one (bootloader, partitions, app) written at
/// offset 0; `manifest.json` next to it is the ESP Web Tools manifest and
/// carries the version. Stable is the firmware; a `preview/` folder is
/// optional (`scripts/build-firmware.sh --preview` makes one), and
/// `channels` says which a folder has, so the apps offer a choice only when
/// there is one.
public struct FirmwareImages: Sendable {
    public enum Channel: String, CaseIterable, Sendable, Identifiable {
        /// The firmware.
        case stable
        /// A newer build, published next to stable only for a while.
        case preview

        public var id: String { rawValue }
    }

    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// Where a board's image sits inside a channel's folder. The 2.4" image
    /// keeps the place it had before there was a second board, so older
    /// links and bundles stay valid.
    public static func relativePath(for board: BoardModel) -> String {
        let file = "glance-esp32-\(board.slug).bin"
        return board == .esp32_2432S024 ? file : "\(board.slug)/\(file)"
    }

    /// The same, from the folder that holds the channels (`preview/` first
    /// for a preview channel).
    public static func relativePath(_ channel: Channel, _ board: BoardModel) -> String {
        (channel == .preview ? "preview/" : "") + relativePath(for: board)
    }

    /// Where the image would be; it may not exist.
    public func url(_ channel: Channel, _ board: BoardModel) -> URL {
        folder.appendingPathComponent(FirmwareImages.relativePath(channel, board))
    }

    /// The image, when this build has it.
    public func image(_ channel: Channel, _ board: BoardModel) -> URL? {
        let u = url(channel, board)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// The version in the manifest next to the image, when there is one.
    public func version(_ channel: Channel, _ board: BoardModel) -> String? {
        image(channel, board).flatMap(FirmwareImages.manifestVersion(nextTo:))
    }

    /// The channels this folder has an image in, for any board, stable
    /// first. Only stable, as `docs/flash/` is published now.
    public var channels: [Channel] {
        Channel.allCases.filter { c in BoardModel.allCases.contains { image(c, $0) != nil } }
    }

    /// Why a channel, named as someone typed it, cannot be written from
    /// this folder; nil when the folder has an image in it for some board.
    /// For example "there is no preview firmware, only stable (0.5.0)".
    public func unavailable(_ name: String) -> String? {
        let have = channels
        if let channel = Channel(rawValue: name), have.contains(channel) { return nil }
        let missing = Channel(rawValue: name) == nil ? "firmware channel \"\(name)\"" : "\(name) firmware"
        guard !have.isEmpty else { return "there is no \(missing): there are no firmware images in \(folder.path)" }
        let offered = have.map { c -> String in
            let v = self.version(c, .esp32_2432S024) ?? self.version(c, .esp32_2432S028)
            return v.map { "\(c.rawValue) (\($0))" } ?? c.rawValue
        }
        return "there is no \(missing), only \(offered.joined(separator: " and "))"
    }

    /// The `version` of the `manifest.json` in the image's folder.
    public static func manifestVersion(nextTo image: URL) -> String? {
        let manifest = image.deletingLastPathComponent().appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["version"] as? String
    }

    /// The folder a command-line tool flashes from: the one given, else
    /// `$GLANCE_FIRMWARE`, else the app bundle's `Resources/Firmware` (the
    /// tools sit in `Contents/MacOS`), else `docs/flash` of the checkout the
    /// tool was built in. The first that holds any image wins, except that
    /// a folder given explicitly is the only one looked in: nil when it
    /// holds none, rather than images from somewhere nobody asked for.
    public static func locate(explicit: String?, environment: [String: String], executable: URL?, checkout: URL?) -> URL? {
        func holdsImages(_ folder: URL) -> Bool {
            let images = FirmwareImages(folder: folder)
            return Channel.allCases.contains { c in BoardModel.allCases.contains { images.image(c, $0) != nil } }
        }
        if let explicit, !explicit.isEmpty {
            let folder = URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath)
            return holdsImages(folder) ? folder : nil
        }
        var candidates: [URL] = []
        if let env = environment["GLANCE_FIRMWARE"], !env.isEmpty { candidates.append(URL(fileURLWithPath: env)) }
        if let executable {
            candidates.append(executable.resolvingSymlinksInPath().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/Firmware"))
        }
        if let checkout { candidates.append(checkout.appendingPathComponent("docs/flash")) }
        return candidates.first(where: holdsImages)
    }

    /// Which board's image to write: the one asked for, else the one the
    /// board said it is (INFO), else nil and the caller has to ask. What
    /// was asked for wins over what the board says: a 2.8" board that was
    /// given the 2.4" image reports the 2.4", and asking is how it is put
    /// right.
    public static func board(requested: BoardModel?, reported: BoardModel?) -> BoardModel? {
        requested ?? reported
    }

    /// A line to show when the image chosen is not for the board that
    /// answered, or nil when they agree (or the board did not say).
    public static func mismatchWarning(chosen: BoardModel, reported: BoardModel?) -> String? {
        guard let reported, reported != chosen else { return nil }
        return "The board on this port runs Glance for the \(reported.displayName); this is the image for the \(chosen.displayName)."
    }
}

/// Asks what answers on a link, the way the engine does: a `BoardSession`
/// handshake (which also searches the base rates), stopped at the first
/// INFO. For tools that flash without an engine, to pick the image for the
/// board that is there.
public enum BoardProbe {
    /// The board's INFO, or nil when nothing answered within `timeout`
    /// seconds. A board that resets when its port opens shows its splash
    /// for about three seconds before it answers, hence the default.
    public static func info(over transport: ByteTransport, queue: DispatchQueue, timeout: Double = 6) -> BoardInfo? {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var found: BoardInfo?
        let session = BoardSession(transport: transport, queue: queue)
        session.onInfo = { info in
            lock.lock()
            let first = found == nil
            if first { found = info }
            lock.unlock()
            if first { done.signal() }
        }
        queue.async { session.start() }
        _ = done.wait(timeout: .now() + timeout)
        queue.sync { session.close() }
        lock.lock()
        defer { lock.unlock() }
        return found
    }

    /// The same on a serial port, opened as the engine opens one.
    public static func info(port: String, timeout: Double = 6) throws -> BoardInfo? {
        let queue = DispatchQueue(label: "glance.probe")
        let serial = try SerialPort(path: port, callbackQueue: queue)
        return info(over: serial, queue: queue, timeout: timeout)
    }
}

extension FirmwareImages {
    /// The board model that the board on a serial port reported, when one
    /// running Glance is connected there.
    public static func reportedBoard(onPort path: String, in boards: [BoardSnapshot]) -> BoardModel? {
        boards.first { snapshot in
            if case .serial(let p) = snapshot.kind { return p == path && snapshot.firmware != nil }
            return false
        }?.firmware?.boardModel
    }
}

extension GlanceEngine {
    /// The board model that the board on a serial port reported, when one
    /// running Glance is connected there.
    public func reportedBoard(onPort path: String) -> BoardModel? {
        FirmwareImages.reportedBoard(onPort: path, in: boards)
    }
}
