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
    @Environment(\.notesUIScale) private var s
    @Environment(\.notesFontScale) private var fs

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
        let buttonSize = nscaled(34, by: s)
        let barHeight = nscaled(56, by: s)
        let sideWidth = min(196, nscaled(196, by: s))
        HStack(spacing: nscaled(12, by: s)) {
            // Left: Sidebar toggle + Emblem + Section Title
            HStack(spacing: nscaled(13, by: s)) {
                NoteIconButton(
                    systemName: "line.3.horizontal",
                    helpText: isSidebarVisible ? "サイドバーを隠す" : "サイドバーを表示",
                    size: buttonSize,
                    iconSize: nfont(17, by: s)
                ) {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        isSidebarVisible.toggle()
                    }
                }

                if scope == .notes {
                    KeepLightbulbEmblem(
                        size: nscaled(30, by: s),
                        iconSize: nfont(16, by: s),
                        cornerRadius: nscaled(8, by: s)
                    )
                } else if case .color(let color) = scope {
                    Circle()
                        .fill(color.swatchColor)
                        .frame(width: nscaled(14, by: s), height: nscaled(14, by: s))
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                        )
                }

                Text(topBarTitle)
                    .font(.system(size: nfont(16, by: fs), weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.leading, NotesSidebarLayout.iconCenter(s) - buttonSize / 2)
            .frame(width: sideWidth, alignment: .leading)

            Spacer(minLength: 8)

            // Centered Keep-style search bar
            HStack(spacing: nscaled(9, by: s)) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: nfont(13, by: s), weight: .medium))
                    .foregroundStyle(searchFocused.wrappedValue ? .primary : .secondary)

                TextField("検索（テキストや #タグ）", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: nfont(13.5, by: fs)))
                    .focused(searchFocused)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: nfont(13, by: s)))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("検索をクリア")
                } else if !searchFocused.wrappedValue {
                    Text("⌘F")
                        .font(.system(size: nfont(10, by: fs), weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, nscaled(5.5, by: s))
                        .padding(.vertical, nscaled(2, by: s))
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: nscaled(4, by: s), style: .continuous))
                }
            }
            .padding(.horizontal, nscaled(13, by: s))
            .frame(height: nscaled(36, by: s))
            .frame(maxWidth: nscaled(500, by: s))
            .background(
                RoundedRectangle(cornerRadius: nscaled(9, by: s), style: .continuous)
                    .fill(searchBarBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: nscaled(9, by: s), style: .continuous)
                    .strokeBorder(
                        searchFocused.wrappedValue
                            ? Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.16)
                            : Color.clear,
                        lineWidth: 1
                    )
            )

            Spacer(minLength: 8)

            // Right utility actions (balanced width so the search bar stays visually centered)
            HStack(spacing: nscaled(4, by: s)) {
                if !isColorScope {
                    NoteIconButton(
                        systemName: selectedColorFilter != nil ? "paintpalette.fill" : "paintpalette",
                        helpText: "色で絞り込み",
                        isActive: selectedColorFilter != nil,
                        activeColor: selectedColorFilter?.swatchColor ?? .accentColor,
                        size: nscaled(30, by: s),
                        iconSize: nfont(13.5, by: s)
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
                    size: nscaled(30, by: s),
                    iconSize: nfont(13.5, by: s)
                ) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                        layoutModeRaw = (layoutMode == .grid ? NotesBoardLayoutMode.list : .grid).rawValue
                    }
                }
            }
            .padding(.trailing, nscaled(16, by: s))
            .frame(width: sideWidth, alignment: .trailing)
        }
        .frame(height: barHeight)
        // 標準のウィンドウボタン直下に開閉ボタンの当たり領域を置く。
        .padding(.top, max(0, 22 - (barHeight - buttonSize) / 2))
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
