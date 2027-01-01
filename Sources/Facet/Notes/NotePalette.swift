import FacetCore
import SwiftUI

// MARK: - macOS Finder-Aligned Note Palette (Light & Dark)

extension NoteColor {
    /// Shared warm amber accent used for pins, floating badges, and undo highlights.
    static let pinAccent = Color(red: 0.96, green: 0.76, blue: 0.18)

    /// Standard macOS tag swatch color shared across the sidebar, color pickers, and launcher.
    var swatchColor: Color {
        switch self {
        case .neutral: return Color(nsColor: .tertiaryLabelColor)
        case .red:     return Color(nsColor: .systemRed)
        case .orange:  return Color(nsColor: .systemOrange)
        case .yellow:  return Color(nsColor: .systemYellow)
        case .green:   return Color(nsColor: .systemGreen)
        case .blue:    return Color(nsColor: .systemBlue)
        case .purple:  return Color(nsColor: .systemPurple)
        case .gray:    return Color(nsColor: .systemGray)
        }
    }

    func cardBackground(for scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            return isDark ? Color(red: 0.125, green: 0.129, blue: 0.141) : Color.white
        case .red:
            return isDark ? Color(red: 0.305, green: 0.155, blue: 0.160) : Color(red: 1.000, green: 0.914, blue: 0.910)
        case .orange:
            return isDark ? Color(red: 0.310, green: 0.205, blue: 0.130) : Color(red: 1.000, green: 0.941, blue: 0.867)
        case .yellow:
            return isDark ? Color(red: 0.294, green: 0.251, blue: 0.125) : Color(red: 1.000, green: 0.970, blue: 0.835)
        case .green:
            return isDark ? Color(red: 0.140, green: 0.255, blue: 0.172) : Color(red: 0.894, green: 0.973, blue: 0.910)
        case .blue:
            return isDark ? Color(red: 0.135, green: 0.215, blue: 0.318) : Color(red: 0.886, green: 0.945, blue: 1.000)
        case .purple:
            return isDark ? Color(red: 0.235, green: 0.165, blue: 0.310) : Color(red: 0.949, green: 0.910, blue: 0.996)
        case .gray:
            return isDark ? Color(red: 0.200, green: 0.204, blue: 0.216) : Color(red: 0.929, green: 0.933, blue: 0.941)
        }
    }

    func cardBorder(for scheme: ColorScheme, isHovered: Bool = false, isEmphasized: Bool = false) -> Color {
        let isDark = scheme == .dark
        switch self {
        case .neutral:
            if isEmphasized {
                return Self.pinAccent.opacity(isDark ? 0.72 : 0.75)
            }
            if isHovered {
                return isDark ? Color.white.opacity(0.32) : Color.black.opacity(0.22)
            }
            return isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
        default:
            let alpha: Double
            if isEmphasized {
                alpha = isDark ? 0.75 : 0.68
            } else if isHovered {
                alpha = isDark ? 0.56 : 0.52
            } else {
                alpha = isDark ? 0.32 : 0.30
            }
            return swatchColor.opacity(alpha)
        }
    }

    static func boardCanvasBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.125, green: 0.129, blue: 0.141) // #202124 Keep Dark
            : Color(red: 0.976, green: 0.978, blue: 0.984)
    }

    static func sidebarActivePill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.255, green: 0.200, blue: 0.110) // #41331C Keep Amber Pill
            : Color(red: 0.996, green: 0.937, blue: 0.765) // #FEEFC3 Keep Light Amber Pill
    }

    static func sidebarActiveText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white
            : Color(red: 0.16, green: 0.13, blue: 0.06)
    }
}
