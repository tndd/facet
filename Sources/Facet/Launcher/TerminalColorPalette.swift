import AppKit
import FacetCore
import SwiftUI

// MARK: - Shared Terminal Color Palette (Dark & Light Adaptive, Cached)

enum TerminalColorPalette {
    // Modern Warp-inspired ANSI 16 colors for dark & light surfaces
    private static let darkANSI16: [(CGFloat, CGFloat, CGFloat)] = [
        (0.18, 0.20, 0.24), // 0 black
        (0.95, 0.42, 0.45), // 1 red
        (0.45, 0.85, 0.56), // 2 green
        (0.95, 0.78, 0.40), // 3 yellow
        (0.44, 0.70, 0.98), // 4 blue
        (0.80, 0.58, 0.96), // 5 magenta
        (0.38, 0.84, 0.86), // 6 cyan
        (0.84, 0.87, 0.91), // 7 white
        (0.46, 0.50, 0.58), // 8 bright black
        (1.00, 0.54, 0.56), // 9 bright red
        (0.58, 0.92, 0.66), // 10 bright green
        (0.99, 0.86, 0.54), // 11 bright yellow
        (0.58, 0.79, 1.00), // 12 bright blue
        (0.87, 0.69, 1.00), // 13 bright magenta
        (0.52, 0.92, 0.94), // 14 bright cyan
        (0.97, 0.98, 1.00)  // 15 bright white
    ]

    private static let lightANSI16: [(CGFloat, CGFloat, CGFloat)] = [
        (0.14, 0.16, 0.20), // 0 black
        (0.78, 0.18, 0.22), // 1 red
        (0.12, 0.56, 0.26), // 2 green
        (0.68, 0.46, 0.04), // 3 yellow
        (0.12, 0.40, 0.80), // 4 blue
        (0.56, 0.22, 0.74), // 5 magenta
        (0.06, 0.52, 0.58), // 6 cyan
        (0.44, 0.47, 0.52), // 7 white
        (0.42, 0.46, 0.52), // 8 bright black
        (0.88, 0.24, 0.28), // 9 bright red
        (0.16, 0.64, 0.32), // 10 bright green
        (0.76, 0.52, 0.06), // 11 bright yellow
        (0.18, 0.48, 0.88), // 12 bright blue
        (0.66, 0.28, 0.84), // 13 bright magenta
        (0.08, 0.60, 0.66), // 14 bright cyan
        (0.22, 0.25, 0.30)  // 15 bright white
    ]

    private static let darkDefaultForegroundColor = NSColor(srgbRed: 0.91, green: 0.93, blue: 0.96, alpha: 1.0)
    private static let lightDefaultForegroundColor = NSColor(srgbRed: 0.13, green: 0.15, blue: 0.19, alpha: 1.0)
    private static let darkDefaultBackgroundColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.12, alpha: 1.0)
    private static let lightDefaultBackgroundColor = NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1.0)

    private static let darkANSI256Table: [NSColor] = buildANSI256Table(isDark: true)
    private static let lightANSI256Table: [NSColor] = buildANSI256Table(isDark: false)

    struct FontSet {
        let regular: NSFont
        let bold: NSFont
        let italic: NSFont
        let boldItalic: NSFont
        let regularUsesSyntheticOblique: Bool
        let boldUsesSyntheticOblique: Bool

        init(size: CGFloat) {
            let reg = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            let bld = NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
            let regIt = NSFontManager.shared.convert(reg, toHaveTrait: .italicFontMask)
            let bldIt = NSFontManager.shared.convert(bld, toHaveTrait: .italicFontMask)
            self.regular = reg
            self.bold = bld
            self.italic = regIt
            self.boldItalic = bldIt
            self.regularUsesSyntheticOblique = !NSFontManager.shared.traits(of: regIt).contains(.italicFontMask)
            self.boldUsesSyntheticOblique = !NSFontManager.shared.traits(of: bldIt).contains(.italicFontMask)
        }

        func font(bold isBold: Bool, italic isItalic: Bool) -> (font: NSFont, syntheticOblique: Bool) {
            switch (isBold, isItalic) {
            case (false, false): return (regular, false)
            case (true, false):  return (bold, false)
            case (false, true):  return (italic, regularUsesSyntheticOblique)
            case (true, true):   return (boldItalic, boldUsesSyntheticOblique)
            }
        }
    }

    static func defaultForeground(isDark: Bool) -> NSColor {
        isDark ? darkDefaultForegroundColor : lightDefaultForegroundColor
    }

    static func defaultBackground(isDark: Bool) -> NSColor {
        isDark ? darkDefaultBackgroundColor : lightDefaultBackgroundColor
    }

    static func nsColor(for color: TerminalColor, isDark: Bool, isForeground: Bool) -> NSColor {
        switch color {
        case .defaultForeground:
            return defaultForeground(isDark: isDark)
        case .defaultBackground:
            return defaultBackground(isDark: isDark)
        case .ansi(let idx):
            return isDark ? darkANSI256Table[Int(idx)] : lightANSI256Table[Int(idx)]
        case .rgb(let r, let g, let b):
            return NSColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
        }
    }

    private static func buildANSI256Table(isDark: Bool) -> [NSColor] {
        let base16 = isDark ? darkANSI16 : lightANSI16
        let levels: [CGFloat] = [0.0, 95.0 / 255.0, 135.0 / 255.0, 175.0 / 255.0, 215.0 / 255.0, 1.0]
        var table: [NSColor] = []
        table.reserveCapacity(256)
        for idx in 0..<256 {
            if idx < 16 {
                let (r, g, b) = base16[idx]
                table.append(NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0))
            } else if idx < 232 {
                let n = idx - 16
                let ri = n / 36
                let gi = (n % 36) / 6
                let bi = n % 6
                table.append(NSColor(srgbRed: levels[ri], green: levels[gi], blue: levels[bi], alpha: 1.0))
            } else {
                let gray = CGFloat(8 + (idx - 232) * 10) / 255.0
                table.append(NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1.0))
            }
        }
        return table
    }

    static func attributes(
        for style: TerminalStyle,
        fonts: FontSet,
        isDark: Bool,
        includeBackground: Bool = true
    ) -> [NSAttributedString.Key: Any] {
        var fg = nsColor(for: style.foreground, isDark: isDark, isForeground: true)
        var bg: NSColor? = (style.background == .defaultBackground)
            ? nil
            : nsColor(for: style.background, isDark: isDark, isForeground: false)

        if style.inverse {
            let resolvedBg = bg ?? defaultBackground(isDark: isDark)
            bg = fg
            fg = resolvedBg
        }
        if style.dim {
            fg = fg.withAlphaComponent(0.62)
        }
        if style.hidden {
            fg = .clear
        }

        let resolvedFont = fonts.font(bold: style.bold, italic: style.italic)
        var attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFont.font,
            .foregroundColor: fg
        ]
        if resolvedFont.syntheticOblique {
            attrs[.obliqueness] = NSNumber(value: 0.18)
        }
        if includeBackground, let bg {
            attrs[.backgroundColor] = bg
        }
        if style.underline {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if style.strikethrough {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        return attrs
    }

    private static var fontSetCache: [Int: FontSet] = [:]

    private static func cachedFontSet(size: CGFloat) -> FontSet {
        let key = Int((size * 4).rounded())
        if let cached = fontSetCache[key] { return cached }
        let built = FontSet(size: size)
        if fontSetCache.count >= 16 { fontSetCache.removeAll() }
        fontSetCache[key] = built
        return built
    }

    /// Builds an `NSAttributedString` directly for `NSTextView`, caching per-`TerminalStyle` attribute dictionaries
    /// and batching edits inside `beginEditing()`/`endEditing()` to avoid O(S^2) SwiftUI `Text(AttributedString)` stalls.
    static func nsAttributedString(for lines: [[TerminalStyledSpan]], fontSize: CGFloat, isDark: Bool) -> NSAttributedString {
        let fonts = cachedFontSet(size: fontSize)
        let mutable = NSMutableAttributedString()
        var styleCache: [TerminalStyle: [NSAttributedString.Key: Any]] = [:]
        styleCache.reserveCapacity(16)
        let newlineAttr = NSAttributedString(string: "\n", attributes: [.font: fonts.regular])

        mutable.beginEditing()
        for (lineIdx, spans) in lines.enumerated() {
            for span in spans {
                let attrs: [NSAttributedString.Key: Any]
                if let cached = styleCache[span.style] {
                    attrs = cached
                } else {
                    let built = attributes(for: span.style, fonts: fonts, isDark: isDark, includeBackground: true)
                    styleCache[span.style] = built
                    attrs = built
                }
                mutable.append(NSAttributedString(string: span.text, attributes: attrs))
            }
            if lineIdx + 1 < lines.count {
                mutable.append(newlineAttr)
            }
        }
        mutable.endEditing()
        return mutable
    }

    static func attributedString(for lines: [[TerminalStyledSpan]], fontSize: CGFloat, isDark: Bool) -> AttributedString {
        AttributedString(nsAttributedString(for: lines, fontSize: fontSize, isDark: isDark))
    }
}
