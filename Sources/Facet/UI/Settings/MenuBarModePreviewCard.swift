import AppKit
import FacetCore
import SwiftUI

// MARK: - 3 Miniature Menu Bar Preview Cards (System Settings Appearance style)

struct MenuBarModePreviewCard: View {
    let mode: MenuBarMode
    let isSelected: Bool
    let antiSleepActive: Bool
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var title: String {
        switch mode {
        case .hidden: return "非表示"
        case .singleIcon: return "アイコン"
        case .expanded: return "状態表示"
        }
    }

    private var subtitle: String {
        switch mode {
        case .hidden: return "Alfred から開く"
        case .singleIcon: return "コンソールアイコン"
        case .expanded: return "CPU・GPU・RAM"
        }
    }

    var body: some View {
        let isDark = colorScheme == .dark
        Button(action: onSelect) {
            VStack(spacing: 8) {
                // Miniature macOS Desktop + Menu Bar
                ZStack(alignment: .top) {
                    // Subtle wallpaper backdrop
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: isDark
                                    ? [Color(red: 0.14, green: 0.17, blue: 0.27), Color(red: 0.10, green: 0.11, blue: 0.17)]
                                    : [Color(red: 0.78, green: 0.85, blue: 0.96), Color(red: 0.88, green: 0.84, blue: 0.96)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    // Translucent top menu bar strip
                    VStack(spacing: 0) {
                        HStack(spacing: 5) {
                            Spacer(minLength: 4)
                            modeGlyph
                            // Mock system icons (Wi-Fi + Battery)
                            Image(systemName: "wifi")
                                .font(.system(size: 7, weight: .semibold))
                                .foregroundStyle(.secondary.opacity(0.65))
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(Color.secondary.opacity(0.55))
                                .frame(width: 11, height: 5.5)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(.ultraThinMaterial)

                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 0.5)

                        Spacer()

                        // Subtle hint inside desktop area for Hidden mode
                        if mode == .hidden {
                            HStack(spacing: 3) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 8, weight: .medium))
                                Text("Facet")
                                    .font(.system(size: 8.5, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.thinMaterial, in: Capsule())
                            .padding(.bottom, 9)
                        }
                    }
                }
                .frame(height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.primary.opacity(0.12),
                            lineWidth: isSelected ? 2.2 : 0.75
                        )
                )
                .shadow(color: isSelected ? Color.accentColor.opacity(0.18) : .clear, radius: 4, y: 1)

                VStack(spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var modeGlyph: some View {
        let activeColor: Color = antiSleepActive ? Color(red: 0.14, green: 0.80, blue: 0.42) : .primary
        switch mode {
        case .hidden:
            EmptyView()
        case .singleIcon:
            FacetConsoleMenuBarGlyph(tint: activeColor)
                .frame(width: 13, height: 11)
        case .expanded:
            HStack(spacing: 3) {
                miniBar(height: 7, color: .blue)
                miniBar(height: 4.5, color: .purple)
                miniBar(height: 8.5, color: .orange)
                Text("24%")
                    .font(.system(size: 7.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(activeColor)
            }
        }
    }

    private func miniBar(height: CGFloat, color: Color) -> some View {
        ZStack(alignment: .bottom) {
            Capsule().fill(Color.primary.opacity(0.15)).frame(width: 2.2, height: 10)
            Capsule().fill(color).frame(width: 2.2, height: height)
        }
    }
}

/// Miniature M-2 Framed Console glyph matching MenuBarRenderer.diamondIcon
struct FacetConsoleMenuBarGlyph: View {
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                .strokeBorder(tint, lineWidth: 1.0)
            VStack(alignment: .leading, spacing: 1.4) {
                barRow(width: 5.0)
                barRow(width: 3.2)
                barRow(width: 6.8)
            }
            .padding(.horizontal, 2.2)
        }
    }

    private func barRow(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(tint.opacity(0.26)).frame(width: 8.2, height: 1.2)
            Capsule().fill(tint).frame(width: width, height: 1.2)
        }
    }
}
