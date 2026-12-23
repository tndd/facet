import AppKit
import SwiftUI
import FacetCore

// MARK: - Responsive Waterfall Masonry Layout (Google Keep Style)

struct MasonryLayout: Layout {
    var minColumnWidth: CGFloat = 220
    var maxColumns: Int = 5
    var spacing: CGFloat = 14
    var forcedColumns: Int? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let availableWidth = resolvedWidth(from: proposal.width)
        let cols = columnCount(for: availableWidth)
        let colWidth = columnWidth(for: availableWidth, columns: cols)

        var heights = Array(repeating: CGFloat(0), count: cols)
        for subview in subviews {
            let col = shortestColumnIndex(in: heights)
            let size = subview.sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
            heights[col] += (heights[col] > 0 ? spacing : 0) + size.height
        }
        return CGSize(width: availableWidth, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let availableWidth = max(1, bounds.width)
        let cols = columnCount(for: availableWidth)
        let colWidth = columnWidth(for: availableWidth, columns: cols)

        var heights = Array(repeating: CGFloat(0), count: cols)
        for subview in subviews {
            let col = shortestColumnIndex(in: heights)
            let size = subview.sizeThatFits(ProposedViewSize(width: colWidth, height: nil))
            let x = bounds.minX + CGFloat(col) * (colWidth + spacing)
            let y = bounds.minY + heights[col] + (heights[col] > 0 ? spacing : 0)

            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: colWidth, height: size.height)
            )
            heights[col] = (y - bounds.minY) + size.height
        }
    }

    private func resolvedWidth(from proposed: CGFloat?) -> CGFloat {
        guard let proposed, proposed.isFinite, proposed > 0 else { return 680 }
        return proposed
    }

    private func columnCount(for width: CGFloat) -> Int {
        if let forced = forcedColumns {
            return max(1, forced)
        }
        let raw = Int(floor((width + spacing) / (minColumnWidth + spacing)))
        return max(1, min(maxColumns, raw))
    }

    private func columnWidth(for width: CGFloat, columns: Int) -> CGFloat {
        let totalSpacing = spacing * CGFloat(max(0, columns - 1))
        return max(120, (width - totalSpacing) / CGFloat(columns))
    }

    private func shortestColumnIndex(in heights: [CGFloat]) -> Int {
        var bestIdx = 0
        var bestHeight = heights[0]
        for idx in 1..<heights.count {
            if heights[idx] < bestHeight - 0.5 {
                bestHeight = heights[idx]
                bestIdx = idx
            }
        }
        return bestIdx
    }
}

// MARK: - Subtle Circular Hover Icon Button (Keep / Apple Native Feel)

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

// MARK: - Shared Color Swatch Strip & Popover

struct NoteColorSwatchButton: View {
    let color: NoteColor
    let isSelected: Bool
    var diameter: CGFloat = 22
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(swatchFill)
                    .frame(width: diameter, height: diameter)
                    .overlay(
                        Circle()
                            .strokeBorder(swatchBorder, lineWidth: isSelected ? 1.8 : 1.0)
                    )

                if color == .neutral && !isSelected {
                    Image(systemName: "drop.halffull")
                        .font(.system(size: diameter * 0.42, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.75))
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: diameter * 0.44, weight: .bold))
                        .foregroundStyle(checkmarkColor)
                }
            }
            .scaleEffect(isHovered ? 1.12 : 1.0)
            .frame(width: diameter + 4, height: diameter + 4)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(color.label)
    }

    private var swatchFill: Color {
        if color == .neutral {
            return colorScheme == .dark ? Color(white: 0.22) : Color.white
        }
        return color.cardBackground(for: colorScheme)
    }

    private var swatchBorder: Color {
        if isSelected {
            return color == .neutral ? Color.accentColor : color.swatchColor
        }
        if color == .neutral {
            return Color.primary.opacity(isHovered ? 0.42 : 0.22)
        }
        return color.swatchColor.opacity(isHovered ? 0.90 : 0.58)
    }

    private var checkmarkColor: Color {
        color == .neutral ? Color.accentColor : color.swatchColor
    }
}

struct NoteColorPickerPopover: View {
    let selectedColor: NoteColor
    let onSelect: (NoteColor) -> Void

    @State private var hoveredColor: NoteColor?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("背景色")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text((hoveredColor ?? selectedColor).label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 4) {
                ForEach(NoteColor.allCases) { color in
                    NoteColorSwatchButton(
                        color: color,
                        isSelected: selectedColor == color,
                        diameter: 22
                    ) {
                        onSelect(color)
                    }
                    .onHover { hovering in
                        hoveredColor = hovering ? color : nil
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Placeholder-Enabled TextEditor

struct PlaceholderTextEditor: View {
    @Binding var text: String
    let placeholder: String
    var fontSize: CGFloat = 13.5
    var lineSpacing: CGFloat = 4

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: fontSize))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 1)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(.system(size: fontSize))
                .lineSpacing(lineSpacing)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
        }
    }
}

// MARK: - Timestamp Formatter

enum NoteTimestampFormatter {
    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "ja_JP")
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let monthDayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "ja_JP")
        df.dateFormat = "M月d日"
        return df
    }()

    private static let fullDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "ja_JP")
        df.dateFormat = "yyyy/M/d"
        return df
    }()

    /// Short card footer label ("たった今", "12分前", "14:32", "昨日", "12月20日").
    static func cardLabel(for date: Date, now: Date = Date()) -> String {
        let secs = now.timeIntervalSince(date)
        if secs < 45 { return "たった今" }
        if secs < 3600 { return "\(Int(secs / 60))分前" }

        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) {
            return timeFormatter.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return "昨日"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return monthDayFormatter.string(from: date)
        }
        return fullDateFormatter.string(from: date)
    }

    /// Editor footer label ("編集: 14:32", "編集: 昨日 18:10", "編集: 12月20日").
    static func editorLabel(for date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) {
            return "編集: \(timeFormatter.string(from: date))"
        }
        if cal.isDateInYesterday(date) {
            return "編集: 昨日 \(timeFormatter.string(from: date))"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return "編集: \(monthDayFormatter.string(from: date))"
        }
        return "編集: \(fullDateFormatter.string(from: date))"
    }
}

// MARK: - Clipboard Copy Helper

enum NoteClipboard {
    static func copy(_ note: NoteItem) {
        let text = note.plainTextForClipboard
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
