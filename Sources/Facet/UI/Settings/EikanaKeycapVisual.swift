import AppKit
import FacetCore
import SwiftUI

// MARK: - Visual Command Eikana Keycap Pair

struct EikanaKeycapVisual: View {
    let swapLeftRight: Bool
    let enabled: Bool

    var body: some View {
        HStack(spacing: 12) {
            eikanaChip(
                side: "左",
                result: swapLeftRight ? "かな" : "英数",
                tint: swapLeftRight ? .purple : .orange
            )
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
            eikanaChip(
                side: "右",
                result: swapLeftRight ? "英数" : "かな",
                tint: swapLeftRight ? .orange : .purple
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .opacity(enabled ? 1.0 : 0.45)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: swapLeftRight)
    }

    private func eikanaChip(side: String, result: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            KeycapView(label: "\(side) ⌘", isEmphasized: enabled, minWidth: 48)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(result)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(enabled ? tint : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(tint.opacity(enabled ? 0.12 : 0.05), in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
