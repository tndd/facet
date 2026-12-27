import SwiftUI
import FacetCore

// 見出しと各行で基準を共有し、倍率を変えてもアイコンの中心を揃える。
enum NotesSidebarLayout {
    static func iconCenter(_ scale: CGFloat) -> CGFloat { nscaled(32, by: scale) }
}

struct NotesBoardSidebar: View {
    @ObservedObject var store: NoteStore
    let scope: NotesBoardScope
    @Binding var isLabelsSectionExpanded: Bool
    @Binding var isColorsSectionExpanded: Bool
    let onSelectScope: (NotesBoardScope) -> Void
    let onOpenLabelsEditor: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.notesUIScale) private var s

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: nscaled(2, by: s)) {
                KeepSidebarPillButton(
                    title: "メモ",
                    isSelected: scope == .notes,
                    count: store.activeNotesCount,
                    action: { onSelectScope(.notes) }
                ) {
                    Image(systemName: "lightbulb")
                        .font(.system(size: nfont(14.5, by: s), weight: scope == .notes ? .semibold : .regular))
                }

                KeepSidebarPillButton(
                    title: "付箋",
                    isSelected: scope == .floating,
                    count: store.floatingNotes.count,
                    action: { onSelectScope(.floating) }
                ) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: nfont(14.5, by: s), weight: scope == .floating ? .semibold : .regular))
                }

                sectionDivider

                KeepSidebarSectionHeader(
                    title: "ラベル",
                    isExpanded: $isLabelsSectionExpanded,
                    trailingActionIcon: "pencil",
                    trailingActionHelp: "ラベルを編集",
                    onTrailingAction: onOpenLabelsEditor
                )

                if isLabelsSectionExpanded {
                    ForEach(store.allLabels, id: \.self) { label in
                        let selected = scope == .label(label)
                        KeepSidebarPillButton(
                            title: label,
                            isSelected: selected,
                            count: store.noteCount(forLabel: label),
                            action: { onSelectScope(.label(label)) }
                        ) {
                            Image(systemName: "tag")
                                .font(.system(size: nfont(14.5, by: s), weight: selected ? .semibold : .regular))
                        }
                    }

                    KeepSidebarPillButton(
                        title: "ラベルの編集",
                        isSelected: false,
                        count: nil,
                        action: onOpenLabelsEditor
                    ) {
                        Image(systemName: "pencil")
                            .font(.system(size: nfont(14.5, by: s), weight: .regular))
                    }
                }

                sectionDivider

                KeepSidebarSectionHeader(
                    title: "色",
                    isExpanded: $isColorsSectionExpanded
                )

                if isColorsSectionExpanded {
                    ForEach(NoteColor.allCases.filter { $0 != .neutral }) { color in
                        let selected = scope == .color(color)
                        KeepSidebarPillButton(
                            title: color.label,
                            isSelected: selected,
                            count: store.noteCount(forColor: color),
                            rowHeight: 35,
                            fontSize: 13,
                            selectedBackground: color.swatchColor.opacity(colorScheme == .dark ? 0.26 : 0.20),
                            selectedTextColor: colorScheme == .dark ? .white : .primary,
                            action: { onSelectScope(.color(color)) }
                        ) {
                            Circle()
                                .fill(color.swatchColor)
                                .frame(width: nscaled(13, by: s), height: nscaled(13, by: s))
                                .overlay(
                                    Circle()
                                        .strokeBorder(color.swatchColor.opacity(0.35), lineWidth: 0.8)
                                )
                        }
                    }
                }

                sectionDivider

                KeepSidebarPillButton(
                    title: "アーカイブ",
                    isSelected: scope == .archive,
                    count: store.archivedCount > 0 ? store.archivedCount : nil,
                    action: { onSelectScope(.archive) }
                ) {
                    Image(systemName: "archivebox")
                        .font(.system(size: nfont(14.5, by: s), weight: scope == .archive ? .semibold : .regular))
                }

                KeepSidebarPillButton(
                    title: "ゴミ箱",
                    isSelected: scope == .trash,
                    count: store.trashedCount > 0 ? store.trashedCount : nil,
                    action: { onSelectScope(.trash) }
                ) {
                    Image(systemName: "trash")
                        .font(.system(size: nfont(14.5, by: s), weight: scope == .trash ? .semibold : .regular))
                }
            }
            .padding(.top, nscaled(10, by: s))
            .padding(.bottom, nscaled(20, by: s))
            .padding(.trailing, nscaled(10, by: s))
        }
        .frame(width: nscaled(224, by: s))
        .frame(maxHeight: .infinity)
    }

    private var sectionDivider: some View {
        Divider()
            .opacity(colorScheme == .dark ? 0.22 : 0.45)
            .padding(.leading, nscaled(22, by: s))
            .padding(.trailing, nscaled(12, by: s))
            .padding(.vertical, nscaled(6, by: s))
    }
}

// MARK: - Unified Right-Rounded Keep Sidebar Pill Button

private struct KeepSidebarPillButton<Leading: View>: View {
    let title: String
    let isSelected: Bool
    let count: Int?
    var rowHeight: CGFloat = 40
    var fontSize: CGFloat = 13.5
    var selectedBackground: Color? = nil
    var selectedTextColor: Color? = nil
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.notesUIScale) private var s
    @Environment(\.notesFontScale) private var fs
    @State private var isHovered = false

    private var pillShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: nscaled(22, by: s),
            topTrailingRadius: nscaled(22, by: s),
            style: .continuous
        )
    }

    private var activeText: Color {
        selectedTextColor ?? NoteColor.sidebarActiveText(for: colorScheme)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: nscaled(25, by: s)) {
                leading()
                    .foregroundStyle(isSelected ? activeText : .secondary)
                    .frame(width: nscaled(20, by: s), alignment: .center)

                Text(title)
                    .font(.system(size: nfont(fontSize, by: fs), weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? activeText : .primary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: nfont(11, by: fs), weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? activeText.opacity(0.75) : Color.secondary.opacity(0.72))
                }
            }
            .padding(.leading, NotesSidebarLayout.iconCenter(s) - nscaled(20, by: s) / 2)
            .padding(.trailing, nscaled(16, by: s))
            .frame(height: nscaled(rowHeight, by: s))
            .background(pillShape.fill(rowBackground))
            .contentShape(pillShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }

    private var rowBackground: Color {
        if isSelected {
            return selectedBackground ?? NoteColor.sidebarActivePill(for: colorScheme)
        }
        if isHovered {
            return Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05)
        }
        return .clear
    }
}

// MARK: - Collapsible Sidebar Section Header

private struct KeepSidebarSectionHeader: View {
    let title: String
    @Binding var isExpanded: Bool
    var trailingActionIcon: String? = nil
    var trailingActionHelp: String? = nil
    var onTrailingAction: (() -> Void)? = nil

    @Environment(\.notesUIScale) private var s
    @Environment(\.notesFontScale) private var fs
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: nscaled(6, by: s)) {
            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: nscaled(6, by: s)) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: nfont(9.5, by: s), weight: .bold))
                        .foregroundStyle(isHovered ? .secondary : .tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: nscaled(12, by: s), height: nscaled(12, by: s))

                    Text(title)
                        .font(.system(size: nfont(11, by: fs), weight: .semibold))
                        .foregroundStyle(isHovered ? .primary : .secondary)

                    Spacer(minLength: 4)
                }
                .padding(.vertical, nscaled(5, by: s))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let icon = trailingActionIcon, let action = onTrailingAction, isHovered {
                NoteIconButton(
                    systemName: icon,
                    helpText: trailingActionHelp ?? "",
                    size: nscaled(20, by: s),
                    iconSize: nfont(10, by: s),
                    action: action
                )
            }
        }
        .padding(.leading, NotesSidebarLayout.iconCenter(s) - nscaled(12, by: s) / 2)
        .padding(.trailing, nscaled(12, by: s))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}
