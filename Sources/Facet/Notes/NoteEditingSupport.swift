import AppKit
import SwiftUI
import FacetCore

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
