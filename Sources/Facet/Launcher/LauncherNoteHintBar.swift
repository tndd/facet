import AppKit
import SwiftUI
import FacetCore

/// メモ入力中に出す、見つかったタグ・色の選択・キー操作の案内。
struct LauncherNoteHintBar: View {
    @ObservedObject var vm: LauncherViewModel
    let searchFocused: FocusState<Bool>.Binding

    private var s: CGFloat { vm.layoutMetrics.scale }

    var body: some View {
        let detectedTags = NoteTagParser.extractTags(from: vm.query)
        return VStack(alignment: .leading, spacing: round(6 * s)) {
            if !detectedTags.isEmpty {
                HStack(spacing: round(5 * s)) {
                    Image(systemName: "tag")
                        .font(.system(size: round(9.5 * s), weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(detectedTags, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.system(size: round(10 * s), weight: .medium))
                            .foregroundStyle(.primary.opacity(0.88))
                            .padding(.horizontal, round(6.5 * s))
                            .padding(.vertical, round(2 * s))
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    Spacer()
                }
            }

            HStack(spacing: round(10 * s)) {
                HStack(spacing: round(5 * s)) {
                    ForEach(NoteColor.allCases) { color in
                        let isSelected = vm.quickNoteColor == color
                        Button {
                            vm.quickNoteColor = color
                            searchFocused.wrappedValue = true
                        } label: {
                            Circle()
                                .fill(color == .neutral ? Color.primary.opacity(0.22) : color.swatchColor)
                                .frame(width: round(10 * s), height: round(10 * s))
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            isSelected ? Color.primary.opacity(0.85) : Color.primary.opacity(0.16),
                                            lineWidth: isSelected ? 1.5 : 0.6
                                        )
                                )
                                .scaleEffect(isSelected ? 1.15 : 1.0)
                                .frame(width: round(15 * s), height: round(15 * s))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(color.label)
                    }
                }

                Spacer(minLength: round(6 * s))

                HStack(spacing: round(8 * s)) {
                    noteKeyHint(key: "#タグ", label: "分類")
                    noteKeyHint(key: "↩", label: "保存")
                    noteKeyHint(key: "⌘↩", label: "改行")
                    noteKeyHint(key: "Esc", label: "閉じる")
                }
            }
        }
        .padding(.horizontal, round(16 * s))
        .padding(.vertical, round(8 * s))
    }

    private func noteKeyHint(key: String, label: String) -> some View {
        HStack(spacing: round(3.5 * s)) {
            Text(key)
                .font(.system(size: round(9.5 * s), weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, round(5 * s))
                .padding(.vertical, round(1.5 * s))
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: round(4 * s), style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: round(4 * s), style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
            Text(label)
                .font(.system(size: round(10 * s), weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}
