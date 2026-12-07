import Foundation

/// A bitmap font: every glyph is a small coverage map (0...255 per pixel).
/// Pixel fonts have coverage of only 0 or 255; fonts rasterised from TrueType
/// carry antialiased edges. Built by `scripts/build-fonts.py` into `.gfont`
/// JSON files under `Assets/fonts`.
public final class Font: @unchecked Sendable {
    public struct Glyph: Sendable {
        public var width: Int
        public var height: Int
        /// Pixels from the pen position to the glyph's left edge.
        public var xOffset: Int
        /// Pixels from the baseline up to the glyph's bottom edge (negative for descenders).
        public var yOffset: Int
        public var advance: Int
        /// Index of the glyph's first pixel in `Font.coverage`.
        public var offset: Int
    }

    public let name: String
    /// Pixels above the baseline, including the tallest glyph.
    public let ascent: Int
    /// Pixels below the baseline.
    public let descent: Int
    public let coverage: [UInt8]
    private let glyphs: [UInt32: Glyph]
    private let fallback: Glyph

    public var lineHeight: Int { ascent + descent }

    private struct File: Decodable {
        struct G: Decodable {
            var w: Int
            var h: Int
            var x: Int
            var y: Int
            var a: Int
            var o: Int
        }

        var name: String
        var ascent: Int
        var descent: Int
        var glyphs: [String: G]
        var coverage: String
    }

    public init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        guard let coverage = Data(base64Encoded: file.coverage) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.name = file.name
        self.ascent = file.ascent
        self.descent = file.descent
        self.coverage = [UInt8](coverage)
        var table: [UInt32: Glyph] = [:]
        for (key, g) in file.glyphs {
            guard let code = UInt32(key), g.o >= 0, g.o + g.w * g.h <= coverage.count else { continue }
            table[code] = Glyph(width: g.w, height: g.h, xOffset: g.x, yOffset: g.y, advance: g.a, offset: g.o)
        }
        self.glyphs = table
        self.fallback = table[0x3F] ?? table[0x20] ?? Glyph(width: 0, height: 0, xOffset: 0, yOffset: 0, advance: 4, offset: 0)
    }

    public func glyph(for scalar: Unicode.Scalar) -> Glyph {
        glyphs[scalar.value] ?? fallback
    }

    public func has(_ scalar: Unicode.Scalar) -> Bool {
        glyphs[scalar.value] != nil
    }

    public func width(of string: String) -> Int {
        string.unicodeScalars.reduce(0) { $0 + glyph(for: $1).advance }
    }

    /// Cuts `string` to fit `width`, ending in "…" (or "..." if the font lacks it).
    public func truncated(_ string: String, toWidth width: Int) -> String {
        guard self.width(of: string) > width else { return string }
        let ellipsis = has("…") ? "…" : "..."
        let room = width - self.width(of: ellipsis)
        var out = String.UnicodeScalarView()
        var used = 0
        for scalar in string.unicodeScalars {
            let advance = glyph(for: scalar).advance
            if used + advance > room { break }
            used += advance
            out.append(scalar)
        }
        // Do not leave a space dangling before the ellipsis.
        while out.last == " " { out.removeLast() }
        return String(out) + ellipsis
    }

    /// Greedy word wrap. Words longer than a line are broken mid-word.
    /// Newlines in the input start a new line.
    public func wrap(_ string: String, width: Int) -> [String] {
        var lines: [String] = []
        for paragraph in string.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = ""
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: true) {
                var word = String(word)
                let candidate = line.isEmpty ? word : line + " " + word
                if self.width(of: candidate) <= width {
                    line = candidate
                    continue
                }
                if !line.isEmpty { lines.append(line) }
                // Break a single over-long word across lines.
                while self.width(of: word) > width, word.unicodeScalars.count > 1 {
                    var head = String.UnicodeScalarView()
                    var used = 0
                    for scalar in word.unicodeScalars {
                        let advance = glyph(for: scalar).advance
                        if used + advance > width, !head.isEmpty { break }
                        used += advance
                        head.append(scalar)
                    }
                    lines.append(String(head))
                    word = String(word.unicodeScalars.dropFirst(head.count))
                }
                line = word
            }
            lines.append(line)
        }
        return lines
    }
}
