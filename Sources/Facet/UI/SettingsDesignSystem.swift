import AppKit
import FacetCore
import SwiftUI

// MARK: - Sidebar Squircle Badge (macOS System Settings style)

struct SidebarIconBadge: View {
    let symbol: String
    let topColor: Color
    let bottomColor: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [topColor, bottomColor],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                )
                .shadow(color: bottomColor.opacity(0.22), radius: 1.5, x: 0, y: 1)

            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .symbolRenderingMode(.hierarchical)
        }
        .frame(width: 22, height: 22)
    }
}

// MARK: - App Icon View (Twilight Prism)

struct FacetAppIconView: View {
    var size: CGFloat = 64

    var body: some View {
        Group {
            if let img = NSApp.applicationIconImage {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.indigo, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.16), radius: size * 0.12, x: 0, y: size * 0.05)
    }
}

// MARK: - Tactile Apple Keycap Pill

struct KeycapView: View {
    let label: String
    var isCapturing: Bool = false
    var isEmphasized: Bool = false
    var minWidth: CGFloat = 40

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let topFill = isCapturing
            ? Color.orange.opacity(isDark ? 0.30 : 0.16)
            : (isEmphasized
                ? Color.accentColor.opacity(isDark ? 0.28 : 0.14)
                : (isDark ? Color.white.opacity(0.13) : Color.white))
        let bottomFill = isCapturing
            ? Color.orange.opacity(isDark ? 0.18 : 0.08)
            : (isEmphasized
                ? Color.accentColor.opacity(isDark ? 0.16 : 0.06)
                : (isDark ? Color.white.opacity(0.07) : Color(nsColor: .controlBackgroundColor)))
        let borderColor = isCapturing
            ? Color.orange
            : (isEmphasized
                ? Color.accentColor.opacity(0.55)
                : (isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.15)))

        Text(label)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(isCapturing ? .orange : (isEmphasized ? Color.accentColor : .primary))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(minWidth: minWidth, minHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [topFill, bottomFill],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: isCapturing ? 1.5 : 0.75)
            )
            .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.10), radius: 0.5, x: 0, y: 1)
    }
}

// MARK: - Action Icon Badge (App Icon or Tinted SF Symbol)

struct ActionIconBadge: View {
    let action: CuratedAction
    var size: CGFloat = 20

    var body: some View {
        if case .launchApp(let path, _) = action,
           let icon = DashboardIconCache.shared.icon(forAppPath: path) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            let meta = symbolMeta(for: action)
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(meta.tint.opacity(0.14))
                meta.symbol.view(size: size * 0.56, mugSize: size * 0.7)
                    .foregroundStyle(meta.tint)
            }
            .frame(width: size, height: size)
        }
    }

    private func symbolMeta(for action: CuratedAction) -> (symbol: ActionSymbol, tint: Color) {
        switch action {
        case .launchApp:              return (.system("app.dashed"), .blue)
        case .toggleAppearance:       return (.system("circle.lefthalf.filled"), .indigo)
        case .keyboardBacklightDown:  return (.system("light.min"), .orange)
        case .keyboardBacklightUp:    return (.system("light.max"), .orange)
        case .startScreenSaver:       return (.system("sparkles.tv"), .purple)
        case .lockScreen:             return (.system("lock.fill"), .red)
        case .switchSpaceLeft:        return (.system("arrow.left.square"), .teal)
        case .switchSpaceRight:       return (.system("arrow.right.square"), .teal)
        case .displayBrightnessDown:  return (.system("sun.min"), .yellow)
        case .displayBrightnessUp:    return (.system("sun.max.fill"), .yellow)
        case .volumeDown:             return (.system("speaker.wave.1.fill"), .pink)
        case .volumeUp:               return (.system("speaker.wave.3.fill"), .pink)
        case .volumeMute:             return (.system("speaker.slash.fill"), .secondary)
        case .eisu:                   return (.system("character"), .blue)
        case .kana:                   return (.system("character.ja"), .blue)
        case .toggleAntiSleep:        return (.mug(filled: true), .green)
        }
    }
}

// MARK: - Subtle Inline Alert Banner (Grouped Form compatible)

struct InlineAlertCard: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.15))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button(buttonTitle, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

/// 値を挟んで − と + を並べる、刻み幅の決まった設定用の操作部品。
struct SettingsStepAdjuster: View {
    let valueLabel: String
    let canDecrement: Bool
    let canIncrement: Bool
    let decrementHelp: String
    let incrementHelp: String
    let onDecrement: () -> Void
    let onIncrement: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onDecrement) {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canDecrement)
            .foregroundStyle(canDecrement ? .primary : .tertiary)
            .help(decrementHelp)

            Divider()
                .frame(height: 14)
                .opacity(0.45)

            Text(valueLabel)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(minWidth: 52)
                .padding(.horizontal, 6)

            Divider()
                .frame(height: 14)
                .opacity(0.45)

            Button(action: onIncrement) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canIncrement)
            .foregroundStyle(canIncrement ? .primary : .tertiary)
            .help(incrementHelp)
        }
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
    }
}

enum SettingsStyle {
    static let rowInset: CGFloat = 2
}

extension View {
    func settingsCaption() -> some View {
        font(.system(size: 11)).foregroundStyle(.secondary)
    }
}
