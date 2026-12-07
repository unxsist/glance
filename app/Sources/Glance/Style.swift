#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import CoreText
import GlanceCore
import GlanceRuntime
import SwiftUI

// The studio borrows the boards' look: the theme's colours, the bundled
// HUD fonts, and the painted greyscale art from app/Assets re-coloured per
// theme exactly as the boards do it. Nothing here is drawn as vector chrome.

/// The theme's colours as SwiftUI colours.
struct Palette: Equatable {
    var theme: Theme
    var name: String { theme.name }

    var background: SwiftUI.Color { c(theme.background) }
    var panel: SwiftUI.Color { c(theme.panel) }
    var edge: SwiftUI.Color { c(theme.edge) }
    var text: SwiftUI.Color { c(theme.text) }
    var dim: SwiftUI.Color { c(theme.textDim) }
    var accent: SwiftUI.Color { c(theme.accent) }
    var accent2: SwiftUI.Color { c(theme.accent2) }
    var ok: SwiftUI.Color { c(theme.ok) }
    var warn: SwiftUI.Color { c(theme.warn) }
    var danger: SwiftUI.Color { c(theme.danger) }

    func tone(_ t: HUD.Tone) -> SwiftUI.Color { c(t.color(theme)) }

    private func c(_ x: GlanceCore.Color) -> SwiftUI.Color {
        SwiftUI.Color(.sRGB, red: Double(x.r) / 255, green: Double(x.g) / 255, blue: Double(x.b) / 255, opacity: Double(x.a) / 255)
    }

    static func == (a: Palette, b: Palette) -> Bool { a.theme.name == b.theme.name }
    static let neon = Palette(theme: .neon)
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.neon
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// The bundled typefaces the boards use, registered for this process.
enum HUDFont {
    static func register() {
        guard let dir = AppPaths.fonts,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasSuffix(".ttf") {
            CTFontManagerRegisterFontsForURL(dir.appendingPathComponent(name) as CFURL, .process, nil)
        }
    }

    /// Orbitron: titles and big numbers.
    static func display(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .bold) -> SwiftUI.Font {
        .custom("Orbitron", size: size).weight(weight)
    }

    /// Chakra Petch: labels and body text.
    static func label(_ size: CGFloat, bold: Bool = false) -> SwiftUI.Font {
        .custom(bold ? "ChakraPetch-Bold" : "ChakraPetch-Medium", size: size)
    }

    /// Share Tech Mono: paths, tokens, logs.
    static func mono(_ size: CGFloat) -> SwiftUI.Font {
        .custom("ShareTechMono-Regular", size: size)
    }
}

/// Painted art from `app/Assets/img`, re-coloured through the theme's ramp
/// and cached as `NSImage`s sized one point per art pixel.
@MainActor
enum Art {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String, tone: HUD.Tone = .accent, theme: Theme, glyph: Bool = false, scale: CGFloat = 1) -> NSImage? {
        let key = "\(name)|\(tone)|\(theme.name)|\(glyph)|\(scale)"
        if let hit = cache[key] { return hit }
        let assets = Assets.shared
        guard assets.imageNames.contains(name) else { return nil }
        let source = assets.image(name)
        let ramp = glyph ? Ramp.glyph(tone.color(theme), theme: theme) : HUD.ramp(tone, theme)
        guard let cg = source.colorized(ramp).cgImage(opaque: false) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(source.width) * scale, height: CGFloat(source.height) * scale))
        cache[key] = image
        return image
    }

    /// The uncoloured art (the bezel photo is already in colour).
    static func file(_ url: URL?) -> NSImage? {
        guard let url else { return nil }
        let key = "file|\(url.path)"
        if let hit = cache[key] { return hit }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache[key] = image
        return image
    }

    static func slice(_ name: String) -> HUD.Slice {
        HUD.slice(RenderContext(), name)
    }
}

extension Bitmap {
    /// A `CGImage` over a copy of the pixels (`0xRRGGBBAA` words).
    func cgImage(opaque: Bool) -> CGImage? {
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) } as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .last
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | alpha.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

// MARK: - Painted pieces

/// A 9-slice painted frame from the HUD kit behind any content.
struct PaintedFrame: View {
    @Environment(\.palette) private var palette
    var name: String
    var tone: HUD.Tone = .accent
    var scale: CGFloat = 1

    var body: some View {
        if let image = Art.image(name, tone: tone, theme: palette.theme, scale: scale) {
            let s = Art.slice(name)
            Image(nsImage: image)
                .resizable(capInsets: EdgeInsets(top: CGFloat(s.inset) * scale, leading: CGFloat(s.insetX) * scale,
                                                 bottom: CGFloat(s.inset) * scale, trailing: CGFloat(s.insetX) * scale),
                           resizingMode: .stretch)
        } else {
            Rectangle().fill(palette.panel).overlay(Rectangle().stroke(palette.edge))
        }
    }
}

/// A glyph icon from the HUD kit (`icon-<name>-24`).
struct HUDIcon: View {
    @Environment(\.palette) private var palette
    var name: String
    var tone: HUD.Tone = .accent
    var size: CGFloat = 20

    var body: some View {
        if let image = Art.image("icon-\(name)-24", tone: tone, theme: palette.theme, glyph: true) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            SwiftUI.Color.clear.frame(width: size, height: size)
        }
    }
}

/// An agent portrait from the HUD kit: the same id always gets the same face.
struct Portrait: View {
    @Environment(\.palette) private var palette
    var id: String
    var size: CGFloat = 40

    var body: some View {
        Image(nsImage: Art.portrait(id, theme: palette.theme)).resizable().interpolation(.high).frame(width: size, height: size)
    }
}

extension Art {
    private static var portraits: [String: NSImage] = [:]

    /// `HUD.avatar` itself (face in its round bezel), drawn at 96 px.
    static func portrait(_ id: String, theme: Theme) -> NSImage {
        let key = "\(id)|\(theme.name)"
        if let hit = portraits[key] { return hit }
        let bitmap = Bitmap(width: 96, height: 96)
        HUD.avatar(Canvas(bitmap), RenderContext(theme: theme), id: id, Rect(0, 0, 96, 96))
        let image = bitmap.cgImage(opaque: false).map { NSImage(cgImage: $0, size: NSSize(width: 48, height: 48)) } ?? NSImage()
        portraits[key] = image
        return image
    }
}

/// A panel with the painted frame, an optional uppercase title and padding.
struct HUDPanel<Content: View>: View {
    @Environment(\.palette) private var palette
    var title: String?
    var tone: HUD.Tone = .accent
    var highlighted = false
    var trailing: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title.uppercased())
                        .font(HUDFont.display(11, .heavy))
                        .tracking(1.5)
                        .foregroundStyle(palette.tone(tone))
                    Spacer()
                    if let trailing {
                        Text(trailing.uppercased()).font(HUDFont.label(11)).foregroundStyle(palette.dim)
                    }
                }
            }
            content
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PaintedFrame(name: highlighted ? (tone == .warn || tone == .danger ? "panel-alert" : "panel-hi") : "panel", tone: tone))
    }
}

/// A small lit status tag, painted from the chip plate.
struct Chip: View {
    @Environment(\.palette) private var palette
    var text: String
    var tone: HUD.Tone = .accent

    var body: some View {
        Text(text.uppercased())
            .font(HUDFont.label(10, bold: true))
            .tracking(0.8)
            // Dark on the lit plate, the way the boards draw their chips.
            .foregroundStyle(palette.background)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(PaintedFrame(name: "chip", tone: tone))
            .fixedSize()
    }
}

/// A status light.
struct StatusDot: View {
    @Environment(\.palette) private var palette
    var tone: HUD.Tone
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(palette.tone(tone))
            .frame(width: size, height: size)
            .shadow(color: palette.tone(tone).opacity(0.8), radius: 3)
    }
}

/// Buttons on the painted key plate, like the boards' touch keys.
struct HUDButtonStyle: ButtonStyle {
    var tone: HUD.Tone = .accent
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        HUDButtonBody(configuration: configuration, tone: tone, compact: compact)
    }
}

private struct HUDButtonBody: View {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var enabled
    let configuration: ButtonStyle.Configuration
    var tone: HUD.Tone
    var compact: Bool

    var body: some View {
        configuration.label
            .font(HUDFont.label(compact ? 11 : 12, bold: true))
            .textCase(.uppercase)
            .tracking(0.8)
            .lineLimit(1)
            .foregroundStyle(enabled ? palette.tone(tone) : palette.dim.opacity(0.6))
            .padding(.horizontal, compact ? 12 : 16)
            .frame(minHeight: compact ? 26 : 32)
            .background(PaintedFrame(name: configuration.isPressed ? "button-pressed" : "button",
                                     tone: enabled ? tone : .dim, scale: compact ? 0.5 : 0.62))
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.7)
    }
}

/// Uppercase small caption.
struct Caption: View {
    @Environment(\.palette) private var palette
    var text: String
    var body: some View {
        Text(text.uppercased()).font(HUDFont.label(10, bold: true)).tracking(1).foregroundStyle(palette.dim)
    }
}

extension HUD.Tone {
    static func of(_ status: BoardStatus) -> HUD.Tone {
        switch status {
        case .live: return .ok
        case .connecting, .flashing: return .warn
        case .unplugged: return .dim
        case .failed: return .danger
        }
    }
}
#endif
