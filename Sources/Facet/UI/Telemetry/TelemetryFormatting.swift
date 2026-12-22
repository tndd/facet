import Foundation

/// Shared, cached formatters for telemetry views (avoids per-redraw `DateFormatter` allocations).
enum TelemetryFormatting {
    private static let hmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let hourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH"
        return f
    }()

    private static let mdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "M/d"
        return f
    }()

    private static let mdHmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    static func timeHM(_ date: Date) -> String { hmFormatter.string(from: date) }
    static func hourOnly(_ date: Date) -> String { hourFormatter.string(from: date) }
    static func monthDay(_ date: Date) -> String { mdFormatter.string(from: date) }
    static func monthDayTime(_ date: Date) -> String { mdHmFormatter.string(from: date) }

    /// Formats duration in seconds as `2時間25分` / `43分` / `25秒`.
    static func duration(seconds: Double) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return "\(Int(clamped.rounded()))秒"
        }
        return duration(minutes: clamped / 60.0)
    }

    /// Formats duration in minutes as `3時間39分` / `3時間` / `40分`.
    static func duration(minutes: Double) -> String {
        let total = max(0, Int(minutes.rounded()))
        let h = total / 60
        let m = total % 60
        if h > 0 && m > 0 { return "\(h)時間\(m)分" }
        if h > 0 { return "\(h)時間" }
        return "\(m)分"
    }

    /// Formats hours concisely as `12.5時間` / `45分`.
    static func compactHours(_ hours: Double) -> String {
        if hours < 1.0 {
            return "\(max(1, Int((hours * 60.0).rounded())))分"
        }
        return String(format: "%.1f時間", hours)
    }

    static func heldDuration(seconds: Int) -> String {
        if seconds >= 3600 {
            return String(format: "%.1f時間", Double(seconds) / 3600.0)
        } else if seconds >= 60 {
            return "\(seconds / 60)分"
        }
        return "\(seconds)秒"
    }

    static func lastCharged(date: Date, percent: Int, now: Date) -> String {
        let cal = Calendar.current
        let timeStr = timeHM(date)
        let dayPrefix: String
        if cal.isDateInToday(date) {
            dayPrefix = "今日"
        } else if cal.isDateInYesterday(date) {
            dayPrefix = "昨日"
        } else {
            let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
            dayPrefix = days == 2 ? "一昨日" : monthDay(date)
        }
        return "最終充電：\(dayPrefix) \(timeStr)（\(percent)%）"
    }

    static func gb(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }

    static func memorySize(_ bytes: UInt64) -> String {
        let gbVal = Double(bytes) / 1_073_741_824
        if gbVal >= 1.0 {
            return String(format: "%.1f GB", gbVal)
        }
        return String(format: "%.0f MB", Double(bytes) / 1_048_576)
    }

    static func integerCount(_ value: Double) -> String {
        let n = Int(value.rounded())
        if n >= 10_000 {
            return String(format: "%.1f万", Double(n) / 10_000.0)
        }
        return "\(n)"
    }
}
