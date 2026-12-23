import SwiftUI
import FacetCore

/// Shared Keep-style warm amber lightbulb emblem (used in NotesBoardTopBar and NotesSettingsPane).
struct KeepLightbulbEmblem: View {
    var size: CGFloat = 26
    var iconSize: CGFloat = 13
    var cornerRadius: CGFloat = 8

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 1.00, green: 0.82, blue: 0.22),
                            Color(red: 0.96, green: 0.67, blue: 0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: "lightbulb.fill")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.orange.opacity(0.24), radius: 2, y: 1)
    }
}

struct NotesBoardTopBar: View {
    let scope: NotesBoardScope
    @Binding var isSidebarVisible: Bool
    @Binding var searchText: String
    @Binding var selectedColorFilter: NoteColor?
    @Binding var layoutModeRaw: String
    var searchFocused: FocusState<Bool>.Binding

    @State private var showColorFilterPopover: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var layoutMode: NotesBoardLayoutMode {
        NotesBoardLayoutMode(rawValue: layoutModeRaw) ?? .grid
    }

    private var isColorScope: Bool {
        if case .color = scope { return true }
        return false
    }

    private var topBarTitle: String {
        switch scope {
        case .notes:            return "メモ"
        case .floating:         return "付箋"
        case .label(let name):  return name
        case .color(let color): return color.label
        case .archive:          return "アーカイブ"
        case .trash:            return "ゴミ箱"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            // Left: Sidebar toggle + Emblem + Section Title
            HStack(spacing: 10) {
                NoteIconButton(
                    systemName: "line.3.horizontal",
                    helpText: isSidebarVisible ? "サイドバーを隠す" : "サイドバーを表示",
                    size: 30,
                    iconSize: 13.5
                ) {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        isSidebarVisible.toggle()
                    }
                }

                if scope == .notes {
                    KeepLightbulbEmblem()
                } else if case .color(let color) = scope {
                    Circle()
                        .fill(color.swatchColor)
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                        )
                }

                Text(topBarTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.leading, 76)
            .frame(minWidth: 196, alignment: .leading)

            Spacer(minLength: 8)

            // Centered Keep-style search bar
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(searchFocused.wrappedValue ? .primary : .secondary)

                TextField("検索（テキストや #タグ）", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused(searchFocused)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("検索をクリア")
                } else if !searchFocused.wrappedValue {
                    Text("⌘F")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 36)
            .frame(maxWidth: 500)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(searchBarBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        searchFocused.wrappedValue
                            ? Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.16)
                            : Color.clear,
                        lineWidth: 1
                    )
            )

            Spacer(minLength: 8)

            // Right utility actions (balanced width so the search bar stays visually centered)
            HStack(spacing: 4) {
                if !isColorScope {
                    NoteIconButton(
                        systemName: selectedColorFilter != nil ? "paintpalette.fill" : "paintpalette",
                        helpText: "色で絞り込み",
                        isActive: selectedColorFilter != nil,
                        activeColor: selectedColorFilter?.swatchColor ?? .accentColor,
                        size: 30,
                        iconSize: 13.5
                    ) {
                        showColorFilterPopover.toggle()
                    }
                    .popover(isPresented: $showColorFilterPopover, arrowEdge: .bottom) {
                        colorFilterPopoverContent
                    }
                }

                NoteIconButton(
                    systemName: layoutMode == .grid ? "rectangle.grid.1x2" : "square.grid.2x2",
                    helpText: layoutMode == .grid ? "リスト表示に切替" : "グリッド表示に切替",
                    size: 30,
                    iconSize: 13.5
                ) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                        layoutModeRaw = (layoutMode == .grid ? NotesBoardLayoutMode.list : .grid).rawValue
                    }
                }
            }
            .padding(.trailing, 16)
            .frame(minWidth: 196, alignment: .trailing)
        }
        .frame(height: 56)
        .background(NoteColor.boardCanvasBackground(for: colorScheme))
    }

    private var searchBarBackground: Color {
        if searchFocused.wrappedValue {
            return colorScheme == .dark ? Color.white.opacity(0.13) : Color.white
        }
        return colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.055)
    }

    private var colorFilterPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("色で絞り込み")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if selectedColorFilter != nil {
                    Button("解除") {
                        selectedColorFilter = nil
                        showColorFilterPopover = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            HStack(spacing: 4) {
                ForEach(NoteColor.allCases) { color in
                    NoteColorSwatchButton(
                        color: color,
                        isSelected: selectedColorFilter == color,
                        diameter: 22
                    ) {
                        selectedColorFilter = (selectedColorFilter == color) ? nil : color
                        showColorFilterPopover = false
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}
