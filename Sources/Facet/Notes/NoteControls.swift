import AppKit
import SwiftUI
import FacetCore

// MARK: - Subtle Circular Hover Icon Button

struct NoteIconButton: View {
    let systemName: String
    let helpText: String
    var isActive: Bool = false
    var activeColor: Color = .accentColor
    var isDestructive: Bool = false
    var size: CGFloat = 26
    var iconSize: CGFloat = 11.5
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: isActive ? .semibold : .medium))
                .foregroundStyle(iconForeground)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(hoverBackground)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(helpText)
    }

    private var iconForeground: Color {
        if isDestructive && isHovered {
            return .red
        }
        if isActive {
            return activeColor
        }
        return isHovered ? .primary : .secondary
    }

    private var hoverBackground: Color {
        if isDestructive && isHovered {
            return Color.red.opacity(0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.09)
        }
        return .clear
    }
}

// MARK: - Theme-Matched Action Pill Button (Editor "完了" & Composer "追加")

enum NoteActionButtonStyle {
    /// Clean translucent surface that blends harmoniously over neutral and all 7 tinted note cards.
    case subtle
    /// Warm amber accent aligned with the Keep lightbulb emblem and sidebar active pill.
    case warmPrimary
}

struct NoteActionButtonLabel: View {
    let title: String
    var style: NoteActionButtonStyle = .subtle
    var scale: CGFloat = 1.0
    var fontScale: CGFloat = 1.0
    var isHovered: Bool = false
    var isDisabled: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fontSize = nfont(12.5, by: fontScale)
        let height = max(round(30 * scale), round(fontSize * 1.95))
        let horizontalPadding = round(16 * scale)
        let cornerRadius = round(8 * scale)

        Text(title)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var foregroundColor: Color {
        if isDisabled {
            return Color.primary.opacity(colorScheme == .dark ? 0.30 : 0.28)
        }
        switch style {
        case .subtle:
            return Color.primary.opacity(isHovered ? 0.96 : 0.86)
        case .warmPrimary:
            return colorScheme == .dark
                ? Color(red: 1.00, green: 0.92, blue: 0.70)
                : Color(red: 0.24, green: 0.17, blue: 0.04)
        }
    }

    private var backgroundColor: Color {
        let isDark = colorScheme == .dark
        if isDisabled {
            return isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.04)
        }
        switch style {
        case .subtle:
            if isHovered {
                return isDark ? Color.white.opacity(0.17) : Color.black.opacity(0.115)
            }
            return isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.065)
        case .warmPrimary:
            if isHovered {
                return NoteColor.pinAccent.opacity(isDark ? 0.34 : 0.40)
            }
            return NoteColor.pinAccent.opacity(isDark ? 0.24 : 0.28)
        }
    }

    private var borderColor: Color {
        let isDark = colorScheme == .dark
        if isDisabled {
            return Color.primary.opacity(isDark ? 0.08 : 0.05)
        }
        switch style {
        case .subtle:
            return Color.primary.opacity(isDark ? (isHovered ? 0.20 : 0.13) : (isHovered ? 0.14 : 0.08))
        case .warmPrimary:
            return NoteColor.pinAccent.opacity(isDark ? (isHovered ? 0.58 : 0.42) : (isHovered ? 0.65 : 0.48))
        }
    }
}

struct NoteActionButton: View {
    let title: String
    var style: NoteActionButtonStyle = .subtle
    var scale: CGFloat = 1.0
    var fontScale: CGFloat = 1.0
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            NoteActionButtonLabel(
                title: title,
                style: style,
                scale: scale,
                fontScale: fontScale,
                isHovered: isHovered && !isDisabled,
                isDisabled: isDisabled
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Label Chip (Keep-Style Pill with Hover Remove)

struct NoteLabelChip: View {
    let name: String
    var scale: CGFloat = 1.0
    var fontScale: CGFloat? = nil
    var onTap: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var fs: CGFloat { fontScale ?? scale }

    var body: some View {
        HStack(spacing: round(4 * scale)) {
            Text(name)
                .font(.system(size: round(10.5 * fs * 2) / 2, weight: .medium))
                .foregroundStyle(.primary.opacity(0.84))
                .lineLimit(1)

            if let onRemove, isHovered {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: round(8.5 * fs * 2) / 2, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: round(13 * scale), height: round(13 * scale))
                        .background(Color.primary.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .help("ラベル「\(name)」を外す")
            }
        }
        .padding(.leading, round(8 * scale))
        .padding(.trailing, (onRemove != nil && isHovered) ? round(4 * scale) : round(8 * scale))
        .padding(.vertical, round(3 * scale))
        .background(
            Capsule()
                .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065))
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), lineWidth: 0.5)
        )
        .contentShape(Capsule())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onTap?()
        }
    }
}
