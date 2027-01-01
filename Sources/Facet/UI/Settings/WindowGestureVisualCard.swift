import AppKit
import FacetCore
import SwiftUI

// MARK: - Window Hover Move & Resize Visual Cards

struct WindowGestureVisualCard: View {
    enum Mode { case move, resize }

    let mode: Mode
    @Binding var enabled: Bool
    @Binding var modifier: ModifierKey

    @Environment(\.colorScheme) private var colorScheme

    private var title: String {
        mode == .move ? "ホバー移動" : "ホバー拡大縮小"
    }

    private var caption: String {
        mode == .move ? "カーソル下のウィンドウを移動" : "近い端・角を基準にリサイズ"
    }

    private var modifierGlyph: String {
        switch modifier {
        case .control: return "⌃"
        case .option:  return "⌥"
        case .command: return "⌘"
        case .shift:   return "⇧"
        }
    }

    var body: some View {
        let isDark = colorScheme == .dark
        VStack(alignment: .leading, spacing: 10) {
            previewCanvas(isDark: isDark)
            headerRow
            modifierRow
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.03) : Color.black.opacity(0.02))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .frame(maxWidth: .infinity)
    }

    private func previewCanvas(isDark: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035))

            miniatureWindow(isDark: isDark)

            KeycapView(label: modifierGlyph, isEmphasized: enabled, minWidth: 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(8)
        }
        .frame(height: 84)
        .opacity(enabled ? 1.0 : 0.65)
    }

    private func miniatureWindow(isDark: Bool) -> some View {
        let dotAlpha = enabled ? 0.85 : 0.35
        let barFill = isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
        let strokeColor = enabled ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12)
        let strokeWidth: CGFloat = enabled ? 1.2 : 0.75

        return VStack(spacing: 0) {
            HStack(spacing: 3) {
                Circle().fill(Color.red.opacity(dotAlpha)).frame(width: 5, height: 5)
                Circle().fill(Color.yellow.opacity(dotAlpha)).frame(width: 5, height: 5)
                Circle().fill(Color.green.opacity(dotAlpha)).frame(width: 5, height: 5)
                Spacer()
            }
            .padding(.horizontal, 6)
            .frame(height: 13)
            .background(barFill)

            windowCenterGlyph
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 96, height: 60)
        .background(isDark ? Color(white: 0.17) : Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: strokeWidth)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.30 : 0.08), radius: 4, y: 2)
    }

    @ViewBuilder
    private var windowCenterGlyph: some View {
        ZStack {
            if mode == .resize {
                VStack(spacing: 0) {
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                }
                HStack(spacing: 0) {
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                    Divider().opacity(0.35)
                    Spacer()
                }
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(enabled ? Color.accentColor : .secondary)
            } else {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(enabled ? Color.accentColor : .secondary)
            }
        }
    }

    private var headerRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(caption)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: $enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private var modifierRow: some View {
        HStack {
            Text("修飾キー")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Picker("", selection: $modifier) {
                ForEach(ModifierKey.allCases, id: \.self) { m in
                    Text(m.shortSymbolLabel).tag(m)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 116)
            .disabled(!enabled)
        }
    }
}

extension ModifierKey {
    var shortSymbolLabel: String {
        switch self {
        case .control: return "⌃ Control"
        case .option:  return "⌥ Option"
        case .command: return "⌘ Command"
        case .shift:   return "⇧ Shift"
        }
    }
}
