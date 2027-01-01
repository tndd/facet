import AppKit
import SwiftUI
import FacetCore

/// ランチャーの結果 1 行。
struct LauncherRowView: View {
    let item: LauncherResultKind
    let icon: NSImage?
    let index: Int
    let isSelected: Bool
    var compact: Bool = false
    var showRevealInFinder: Bool = false
    var accent: Color = .accentColor
    var scale: CGFloat = 1.0

    var body: some View {
        HStack(spacing: round(10 * scale)) {
            rowIcon
                .frame(width: round((compact ? 24 : 32) * scale), height: round((compact ? 24 : 32) * scale))

            VStack(alignment: .leading, spacing: round(1.5 * scale)) {
                Text(item.title)
                    .font(.system(size: round((compact ? 13 : 15) * scale), weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(showRevealInFinder ? "Finder で開く" : item.subtitle)
                    .font(.system(size: round((compact ? 9.5 : 9.5) * scale), weight: showRevealInFinder ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.86) : (showRevealInFinder ? accent : Color.secondary.opacity(0.92)))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: round(6 * scale))

            if let badge = item.badgeText {
                Text(badge)
                    .font(.system(size: round(10 * scale), weight: .medium))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.94) : Color.secondary)
                    .padding(.horizontal, round(6 * scale))
                    .padding(.vertical, round(2 * scale))
                    .background(
                        isSelected ? Color.white.opacity(0.18) : Color.primary.opacity(0.08),
                        in: Capsule()
                    )
            }

            if !compact && index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: round(10.5 * scale), weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.88) : Color.secondary.opacity(0.82))
                    .frame(minWidth: round(24 * scale), alignment: .trailing)
            }
        }
        .padding(.horizontal, round(10 * scale))
        .padding(.vertical, round((compact ? 6 : 7) * scale))
        .background(
            isSelected
                ? RoundedRectangle(cornerRadius: round(9 * scale), style: .continuous)
                    .fill(accent)
                : nil
        )
    }

    @ViewBuilder
    private var rowIcon: some View {
        if let nsImage = icon {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else if case .command(let cmd) = item {
            ZStack {
                RoundedRectangle(cornerRadius: round(7 * scale), style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.22) : cmd.tint.opacity(0.18))
                Image(systemName: cmd.symbol)
                    .font(.system(size: round(14 * scale), weight: .semibold))
                    .foregroundStyle(isSelected ? .white : cmd.tint)
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: round(6 * scale), style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.20) : Color.teal.opacity(0.15))
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: round(12 * scale), weight: .semibold))
                    .foregroundStyle(isSelected ? .white : .teal)
            }
        }
    }
}
