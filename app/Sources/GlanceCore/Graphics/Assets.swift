import Foundation

/// Loads fonts (`fonts/<name>.gfont`) and images (`img/<name>.qoi`) from the
/// assets folder and caches them. Missing assets never crash: a missing image
/// gives a magenta checkerboard and a missing font falls back to any font
/// that loaded, so a bad name is obvious on screen.
public final class Assets: @unchecked Sendable {
    public static let shared = Assets()

    public let root: URL?
    private var fonts: [String: Font] = [:]
    private var images: [String: Bitmap] = [:]
    private let lock = NSLock()

    /// - Parameter root: the folder holding `fonts/` and `img/`. When nil it is
    ///   searched for: `$GLANCE_ASSETS`, the app bundle's `Resources/Assets`,
    ///   `Assets` next to the executable, then `app/Assets` in the source tree.
    public init(root: URL? = nil) {
        self.root = root ?? Assets.locate()
    }

    static func locate(sourceFile: String = #filePath) -> URL? {
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["GLANCE_ASSETS"], !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("Assets"))
        }
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("Assets"))
        }
        // app/Sources/GlanceCore/Graphics/Assets.swift -> app/Assets
        candidates.append(
            URL(fileURLWithPath: sourceFile)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Assets")
        )
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("fonts").path) }
    }

    /// Names of the fonts on disk, without extension.
    public var fontNames: [String] { names(in: "fonts", ext: "gfont") }
    /// Names of the images on disk, without extension.
    public var imageNames: [String] { names(in: "img", ext: "qoi") }

    public func font(_ name: String) -> Font {
        lock.lock()
        defer { lock.unlock() }
        if let font = fonts[name] { return font }
        if let url = root?.appendingPathComponent("fonts/\(name).gfont"),
           let data = try? Data(contentsOf: url), let font = try? Font(data: data) {
            fonts[name] = font
            return font
        }
        // Wrong name: use any font that exists rather than drawing nothing.
        if let any = fonts.values.first { return any }
        for other in names(in: "fonts", ext: "gfont") {
            if let url = root?.appendingPathComponent("fonts/\(other).gfont"),
               let data = try? Data(contentsOf: url), let font = try? Font(data: data) {
                fonts[other] = font
                return font
            }
        }
        return Assets.emptyFont
    }

    public func hasImage(_ name: String) -> Bool {
        guard let url = root?.appendingPathComponent("img/\(name).qoi") else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func image(_ name: String) -> Bitmap {
        lock.lock()
        defer { lock.unlock() }
        if let image = images[name] { return image }
        if let url = root?.appendingPathComponent("img/\(name).qoi"),
           let data = try? Data(contentsOf: url), let image = try? Bitmap(qoi: data) {
            images[name] = image
            return image
        }
        let missing = Assets.missingImage
        images[name] = missing
        return missing
    }

    /// Drops cached assets so edited files are re-read (hot reload).
    public func reload() {
        lock.lock()
        fonts.removeAll()
        images.removeAll()
        lock.unlock()
    }

    private func names(in folder: String, ext: String) -> [String] {
        guard let dir = root?.appendingPathComponent(folder),
              let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return files.filter { $0.hasSuffix("." + ext) }.map { String($0.dropLast(ext.count + 1)) }.sorted()
    }

    static let missingImage: Bitmap = {
        let bitmap = Bitmap(width: 16, height: 16)
        for y in 0..<16 {
            for x in 0..<16 { bitmap[x, y] = (x / 4 + y / 4) % 2 == 0 ? Color(0xFF00FF) : Color(0x200020) }
        }
        return bitmap
    }()

    static let emptyFont: Font = {
        let json = #"{"name":"empty","ascent":8,"descent":2,"glyphs":{},"coverage":""}"#
        return try! Font(data: Data(json.utf8))
    }()
}
