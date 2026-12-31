import Foundation

// MARK: - Terminal Color & Style

public enum TerminalColor: Equatable, Hashable, Sendable {
    case defaultForeground
    case defaultBackground
    case ansi(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct TerminalStyle: Equatable, Hashable, Sendable {
    public var foreground: TerminalColor
    public var background: TerminalColor
    public var bold: Bool
    public var dim: Bool
    public var italic: Bool
    public var underline: Bool
    public var inverse: Bool
    public var hidden: Bool
    public var strikethrough: Bool

    public static let `default` = TerminalStyle(
        foreground: .defaultForeground,
        background: .defaultBackground,
        bold: false,
        dim: false,
        italic: false,
        underline: false,
        inverse: false,
        hidden: false,
        strikethrough: false
    )

    public init(
        foreground: TerminalColor = .defaultForeground,
        background: TerminalColor = .defaultBackground,
        bold: Bool = false,
        dim: Bool = false,
        italic: Bool = false,
        underline: Bool = false,
        inverse: Bool = false,
        hidden: Bool = false,
        strikethrough: Bool = false
    ) {
        self.foreground = foreground
        self.background = background
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.inverse = inverse
        self.hidden = hidden
        self.strikethrough = strikethrough
    }
}

// MARK: - Terminal Grid Cell

public struct TerminalCell: Equatable, Sendable {
    public var character: Character
    public var style: TerminalStyle
    /// `1` = standard cell, `2` = wide character lead cell, `0` = continuation cell after a wide character.
    public var width: UInt8

    public static let blank = TerminalCell(character: " ", style: .default, width: 1)

    public init(character: Character = " ", style: TerminalStyle = .default, width: UInt8 = 1) {
        self.character = character
        self.style = style
        self.width = width
    }
}

// MARK: - Styled Output Spans (for Warp-style Command Blocks)

public struct TerminalStyledSpan: Equatable, Sendable {
    public var text: String
    public var style: TerminalStyle

    public init(text: String, style: TerminalStyle = .default) {
        self.text = text
        self.style = style
    }
}

/// Lightweight line-oriented output buffer for a single Warp-style command block.
/// Properly handles `\r` progress overwrites, `\b`, `\t`, wide CJK/emoji cells, combining scalars, ANSI colors, and `CSI K` line clears.
