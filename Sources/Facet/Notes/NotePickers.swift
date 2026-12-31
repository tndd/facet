import AppKit
import SwiftUI
import FacetCore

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
