import Foundation

/// The board's logical screen size. Screens are laid out for landscape.
public enum Display {
    public static let width = 320
    public static let height = 240
    public static let bounds = Rect(0, 0, width, height)
}

/// Colours and fonts shared by every screen, so the whole deck re-skins at once.
public struct Theme: Sendable {
    public var name: String

    /// Deepest background.
    public var background: Color
    /// Fill of raised panels.
    public var panel: Color
    /// Panel outlines and dividers.
    public var edge: Color
    public var text: Color
    public var textDim: Color
    /// Primary neon: selection, live data, the brand colour.
    public var accent: Color
    /// Secondary neon: highlights and contrast against `accent`.
    public var accent2: Color
    public var ok: Color
    /// "Needs you" and caution.
    public var warn: Color
    public var danger: Color

    public init(
        name: String, background: Color, panel: Color, edge: Color, text: Color, textDim: Color,
        accent: Color, accent2: Color, ok: Color, warn: Color, danger: Color
    ) {
        self.name = name
        self.background = background
        self.panel = panel
        self.edge = edge
        self.text = text
        self.textDim = textDim
        self.accent = accent
        self.accent2 = accent2
        self.ok = ok
        self.warn = warn
        self.danger = danger
    }

    /// Default look: cyan and magenta neon on blue-black.
    public static let neon = Theme(
        name: "Neon",
        background: Color(0x05070D), panel: Color(0x0C1220), edge: Color(0x1E3A5C),
        text: Color(0xD8F3FF), textDim: Color(0x5F7F99),
        accent: Color(0x00E5FF), accent2: Color(0xFF2BD6),
        ok: Color(0x39FF88), warn: Color(0xFFC400), danger: Color(0xFF3355)
    )

    /// Amber phosphor terminal.
    public static let amber = Theme(
        name: "Amber",
        background: Color(0x0A0600), panel: Color(0x171003), edge: Color(0x5C3D0A),
        text: Color(0xFFD9A0), textDim: Color(0x9A6E2E),
        accent: Color(0xFFA400), accent2: Color(0xFF5A1F),
        ok: Color(0xC8FF4D), warn: Color(0xFFE14D), danger: Color(0xFF4326)
    )

    /// Green-on-black, for the purists.
    public static let matrix = Theme(
        name: "Matrix",
        background: Color(0x000500), panel: Color(0x031207), edge: Color(0x0F4A1E),
        text: Color(0xC8FFD4), textDim: Color(0x3E8F55),
        accent: Color(0x2BFF6A), accent2: Color(0xB8FF2B),
        ok: Color(0x2BFF6A), warn: Color(0xFFE14D), danger: Color(0xFF4D4D)
    )

    public static let all: [Theme] = [.neon, .amber, .matrix]
}

/// Font roles. Pixel fonts stay crisp at small sizes on the 2.4" panel; the
/// antialiased faces are for headings and big numerals.
public struct Fonts {
    let assets: Assets

    /// 5x8 pixel font: fine print, axis labels.
    public var tiny: Font { assets.font("pixel-5x8") }
    /// 6x12 pixel font: dense lists, terminal text.
    public var small: Font { assets.font("pixel-6x12") }
    /// 8x16 pixel font: default body text.
    public var body: Font { assets.font("pixel-8x16") }
    /// 12x24 pixel font: large terminal-style text.
    public var large: Font { assets.font("pixel-12x24") }
    public var mono: Font { assets.font("mono-12") }
    public var label: Font { assets.font("label-14") }
    public var labelSmall: Font { assets.font("label-12") }
    public var labelBold: Font { assets.font("label-bold-14") }
    public var heading: Font { assets.font("label-bold-18") }
    /// Wide techno face for titles.
    public var title: Font { assets.font("display-14") }
    public var titleLarge: Font { assets.font("display-18") }
    public var display: Font { assets.font("display-24") }
    public var displayLarge: Font { assets.font("display-36") }
    /// Digits and `:.%$-+/` only, plus A P M.
    public var numeral: Font { assets.font("display-56") }
    /// Digits and `:.%$-+/` only.
    public var numeralHuge: Font { assets.font("display-80") }
}

/// Everything a screen needs to draw one frame.
public struct RenderContext {
    /// Seconds since the deck started; drive animations from this.
    public var time: Double
    /// Wall-clock time.
    public var date: Date
    public var theme: Theme
    public var assets: Assets
    /// Number of agents waiting for the user. When above zero the deck draws
    /// its "needs you" marker over the top-right corner of every page, so
    /// headers keep that corner clear.
    public var attention: Int

    public var fonts: Fonts { Fonts(assets: assets) }

    public init(time: Double = 0, date: Date = Date(), theme: Theme = .neon, assets: Assets = .shared, attention: Int = 0) {
        self.time = time
        self.date = date
        self.theme = theme
        self.assets = assets
        self.attention = attention
    }

    /// 0...1 triangle wave with the given period, for pulsing indicators.
    public func pulse(period: Double = 1.2) -> Double {
        let phase = (time / period).truncatingRemainder(dividingBy: 1)
        return phase < 0.5 ? phase * 2 : (1 - phase) * 2
    }
}
