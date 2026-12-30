import AppKit
import SwiftUI
import FacetCore

// MARK: - Notes UI & Font Scale Environment

private struct NotesUIScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

private struct NotesFontScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
    var notesUIScale: CGFloat {
        get { self[NotesUIScaleKey.self] }
        set { self[NotesUIScaleKey.self] = newValue }
    }

    var notesFontScale: CGFloat {
        get { self[NotesFontScaleKey.self] }
        set { self[NotesFontScaleKey.self] = newValue }
    }
}

/// Helper to round scaled dimensions to crisp half-points / whole points.
@inline(__always)
func nscaled(_ value: CGFloat, by scale: CGFloat) -> CGFloat {
    round(value * scale)
}

@inline(__always)
func nfont(_ value: CGFloat, by scale: CGFloat) -> CGFloat {
    round(value * scale * 2) / 2
}

// MARK: - Zero-Overhead Frame Anchor Bridge (for Google Keep Card Zoom Transition)

/// Holds a weak reference to an underlying NSView so card coordinates can be queried
/// on demand (e.g. on click / close) without triggering SwiftUI state updates while scrolling.
final class NoteViewAnchorBox {
    weak var view: NSView?

    func frame(in rootBox: NoteViewAnchorBox) -> CGRect? {
        guard let source = view, let root = rootBox.view,
              source.window != nil, source.window === root.window else {
            return nil
        }
        let rect = source.convert(source.bounds, to: root)
        guard rect.width > 1, rect.height > 1 else { return nil }
        return rect
    }
}

private final class FlippedAnchorNSView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PassthroughAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Transparent AppKit view placed behind the board root (with `isFlipped = true`) or behind a note card.
struct NoteViewAnchorReporter: NSViewRepresentable {
    let box: NoteViewAnchorBox
    var isFlippedRoot: Bool = false

    func makeNSView(context: Context) -> NSView {
        let view: NSView = isFlippedRoot ? FlippedAnchorNSView() : PassthroughAnchorNSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}

// MARK: - Responsive Waterfall Masonry Layout (Google Keep Style)

struct MasonryLayout: Layout {
    var minColumnWidth: CGFloat = 230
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
        return max(140, (width - totalSpacing) / CGFloat(columns))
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

// MARK: - Wrapping Flow Layout for Label Chips

struct FlowTagLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let maxWidth = (proposal.width ?? 240).isFinite ? max(60, proposal.width ?? 240) : 240
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}

// MARK: - Subtle Circular Hover Icon Button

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

// MARK: - Theme-Matched Action Pill Button (Editor "完了" & Composer "追加")

enum NoteActionButtonStyle {
    /// Clean translucent surface that blends harmoniously over neutral and all 7 tinted note cards.
    case subtle
    /// Warm amber accent aligned with the Keep lightbulb emblem and sidebar active pill.
    case warmPrimary
}

struct NoteActionButtonLabel: View {
    let title: String
    var style: NoteActionButtonStyle = .subtle
    var scale: CGFloat = 1.0
    var fontScale: CGFloat = 1.0
    var isHovered: Bool = false
    var isDisabled: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fontSize = nfont(12.5, by: fontScale)
        let height = max(round(30 * scale), round(fontSize * 1.95))
        let horizontalPadding = round(16 * scale)
        let cornerRadius = round(8 * scale)

        Text(title)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var foregroundColor: Color {
        if isDisabled {
            return Color.primary.opacity(colorScheme == .dark ? 0.30 : 0.28)
        }
        switch style {
        case .subtle:
            return Color.primary.opacity(isHovered ? 0.96 : 0.86)
        case .warmPrimary:
            return colorScheme == .dark
                ? Color(red: 1.00, green: 0.92, blue: 0.70)
                : Color(red: 0.24, green: 0.17, blue: 0.04)
        }
    }

    private var backgroundColor: Color {
        let isDark = colorScheme == .dark
        if isDisabled {
            return isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.04)
        }
        switch style {
        case .subtle:
            if isHovered {
                return isDark ? Color.white.opacity(0.17) : Color.black.opacity(0.115)
            }
            return isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.065)
        case .warmPrimary:
            if isHovered {
                return NoteColor.pinAccent.opacity(isDark ? 0.34 : 0.40)
            }
            return NoteColor.pinAccent.opacity(isDark ? 0.24 : 0.28)
        }
    }

    private var borderColor: Color {
        let isDark = colorScheme == .dark
        if isDisabled {
            return Color.primary.opacity(isDark ? 0.08 : 0.05)
        }
        switch style {
        case .subtle:
            return Color.primary.opacity(isDark ? (isHovered ? 0.20 : 0.13) : (isHovered ? 0.14 : 0.08))
        case .warmPrimary:
            return NoteColor.pinAccent.opacity(isDark ? (isHovered ? 0.58 : 0.42) : (isHovered ? 0.65 : 0.48))
        }
    }
}

struct NoteActionButton: View {
    let title: String
    var style: NoteActionButtonStyle = .subtle
    var scale: CGFloat = 1.0
    var fontScale: CGFloat = 1.0
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            NoteActionButtonLabel(
                title: title,
                style: style,
                scale: scale,
                fontScale: fontScale,
                isHovered: isHovered && !isDisabled,
                isDisabled: isDisabled
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

// MARK: - Label Chip (Keep-Style Pill with Hover Remove)

struct NoteLabelChip: View {
    let name: String
    var scale: CGFloat = 1.0
    var fontScale: CGFloat? = nil
    var onTap: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var fs: CGFloat { fontScale ?? scale }

    var body: some View {
        HStack(spacing: round(4 * scale)) {
            Text(name)
                .font(.system(size: round(10.5 * fs * 2) / 2, weight: .medium))
                .foregroundStyle(.primary.opacity(0.84))
                .lineLimit(1)

            if let onRemove, isHovered {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: round(8.5 * fs * 2) / 2, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: round(13 * scale), height: round(13 * scale))
                        .background(Color.primary.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .help("ラベル「\(name)」を外す")
            }
        }
        .padding(.leading, round(8 * scale))
        .padding(.trailing, (onRemove != nil && isHovered) ? round(4 * scale) : round(8 * scale))
        .padding(.vertical, round(3 * scale))
        .background(
            Capsule()
                .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065))
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), lineWidth: 0.5)
        )
        .contentShape(Capsule())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            onTap?()
        }
    }
}

// MARK: - Label Picker Popover (Search, Toggle, Create New)

struct NoteLabelPickerPopover: View {
    let availableLabels: [String]
    let selectedLabels: [String]
    let onToggle: (String) -> Void
    let onCreateAndAdd: (String) -> Void

    @State private var inputText: String = ""
    @FocusState private var inputFocused: Bool

    private var trimmedInput: String {
        NoteTagParser.normalize(inputText)
    }

    private var filteredLabels: [String] {
        guard !trimmedInput.isEmpty else { return availableLabels }
        let q = trimmedInput.lowercased()
        return availableLabels.filter { $0.lowercased().contains(q) }
    }

    private var exactMatchExists: Bool {
        guard !trimmedInput.isEmpty else { return true }
        return availableLabels.contains { $0.caseInsensitiveCompare(trimmedInput) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ラベル")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Image(systemName: "number")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                TextField("ラベルを検索・作成…", text: $inputText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($inputFocused)
                    .onSubmit {
                        submitCreationIfNeeded()
                    }
                if !inputText.isEmpty {
                    Button {
                        inputText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            if !filteredLabels.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredLabels, id: \.self) { label in
                            let isSelected = selectedLabels.contains { $0.caseInsensitiveCompare(label) == .orderedSame }
                            Button {
                                onToggle(label)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 13))
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                    Text(label)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4.5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 168)
            } else if trimmedInput.isEmpty {
                Text("まだラベルがありません")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
            }

            if !exactMatchExists && !trimmedInput.isEmpty {
                Divider().opacity(0.45)
                Button {
                    submitCreationIfNeeded()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.accentColor)
                        Text("「\(trimmedInput)」を作成")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(width: 224)
        .onAppear {
            inputFocused = true
        }
    }

    private func submitCreationIfNeeded() {
        let candidate = trimmedInput
        guard !candidate.isEmpty else { return }
        if let existing = availableLabels.first(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }) {
            onToggle(existing)
        } else {
            onCreateAndAdd(candidate)
        }
        inputText = ""
    }
}

// MARK: - Live `#tag` Suggestion Strip (for Composer & Editor)

struct InlineHashtagSuggestionStrip: View {
    let prefix: String
    let existingLabels: [String]
    var scale: CGFloat = 1.0
    var fontScale: CGFloat? = nil
    let onPick: (String) -> Void

    private var fs: CGFloat { fontScale ?? scale }

    private var matches: [String] {
        if prefix.isEmpty {
            return Array(existingLabels.prefix(6))
        }
        let q = prefix.lowercased()
        return Array(existingLabels.filter { $0.lowercased().contains(q) }.prefix(6))
    }

    private var exactExists: Bool {
        guard !prefix.isEmpty else { return true }
        return existingLabels.contains { $0.caseInsensitiveCompare(prefix) == .orderedSame }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: round(6 * scale)) {
                Image(systemName: "tag")
                    .font(.system(size: round(10.5 * fs * 2) / 2, weight: .semibold))
                    .foregroundStyle(.secondary)

                ForEach(matches, id: \.self) { label in
                    Button {
                        onPick(label)
                    } label: {
                        Text("#\(label)")
                            .font(.system(size: round(11 * fs * 2) / 2, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, round(8 * scale))
                            .padding(.vertical, round(3 * scale))
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if !prefix.isEmpty && !exactExists {
                    Button {
                        onPick(prefix)
                    } label: {
                        HStack(spacing: round(3 * scale)) {
                            Image(systemName: "plus")
                                .font(.system(size: round(9.5 * fs * 2) / 2, weight: .bold))
                            Text("#\(prefix) を作成")
                                .font(.system(size: round(11 * fs * 2) / 2, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, round(8 * scale))
                        .padding(.vertical, round(3 * scale))
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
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
                        .shadow(color: color == .neutral ? .clear : Color.black.opacity(0.28), radius: 1, y: 0.5)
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
        return color.swatchColor
    }

    private var swatchBorder: Color {
        if isSelected {
            return color == .neutral
                ? Color.primary.opacity(colorScheme == .dark ? 0.85 : 0.72)
                : Color.primary.opacity(colorScheme == .dark ? 0.75 : 0.35)
        }
        if color == .neutral {
            return Color.primary.opacity(isHovered ? 0.45 : 0.24)
        }
        return Color.black.opacity(colorScheme == .dark ? (isHovered ? 0.35 : 0.20) : (isHovered ? 0.24 : 0.12))
    }

    private var checkmarkColor: Color {
        color == .neutral ? Color.primary : Color.white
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

    static func cardLabel(for date: Date, now: Date = Date()) -> String {
        let secs = now.timeIntervalSince(date)
        if secs < 45 { return "たった今" }
        if secs < 3600 { return "\(Int(secs / 60))分前" }

        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
        if days == 0 {
            return timeFormatter.string(from: date)
        }
        if days == 1 {
            return "昨日"
        }
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return monthDayFormatter.string(from: date)
        }
        return fullDateFormatter.string(from: date)
    }

    static func editorLabel(for date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
        if days == 0 {
            return "編集: \(timeFormatter.string(from: date))"
        }
        if days == 1 {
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
