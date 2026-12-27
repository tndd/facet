import Foundation

/// Shared `pmset` execution and log-line parsing utilities used by both `PowerlogReader` and `SleepDiagnostics`.
internal enum PmsetUtilities {
    static func run(_ arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    enum Event {
        case sleep, darkWake, wake, request
    }

    // メッセージ内の DarkWake（予約や診断ログ）と実際のイベント種別を区別する。
    static func event(in line: Substring) -> Event? {
        let fields = line.dropFirst(25).split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let kind = fields.first else { return nil }
        switch kind {
        case "Sleep" where line.contains("Entering Sleep"): return .sleep
        case "DarkWake": return line.contains("DarkWake to FullWake") ? .wake : .darkWake
        case "Wake" where line.contains("DarkWake to FullWake"): return .wake
        case "Wake" where line.contains("Wake Requests"): return .request
        case "Wake" where line.contains("Wake from") || line.contains("Wake:"): return .wake
        default: return nil
        }
    }

    static func makeLogDateFormatter() -> DateFormatter {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return df
    }

    /// Extracts the integer percentage after `"Charge:"` from a `pmset -g log` line, if present.
    static func chargePercent(in line: Substring) -> Int? {
        guard let range = line.range(of: "Charge:") else { return nil }
        let after = line[range.upperBound...].drop(while: { $0 == " " })
        let digits = after.prefix(while: { $0.isNumber })
        guard let pct = Int(digits), (0...100).contains(pct) else { return nil }
        return pct
    }
}

extension PowerlogReader {
    /// Fallback parser for `pmset -g log` in case Powerlog schema changes in a future macOS release.
    public static func parsePmsetLog(_ output: String, now: Date = Date(), hours: Double = 36.0) -> BatteryBackfillResult {
        let cutoff = now.addingTimeInterval(-hours * 3600.0)
        let df = PmsetUtilities.makeLogDateFormatter()

        var samples: [BatterySample] = []
        var lastChargedDate: Date?
        var lastChargedPercent: Int?

        for line in output.split(separator: "\n") {
            guard line.count >= 26, line.contains("Charge:") else { continue }
            let datePrefix = String(line.prefix(25))
            guard let date = df.date(from: datePrefix),
                  let pct = PmsetUtilities.chargePercent(in: line) else { continue }

            let isAC = line.contains("Using AC")
            let event = PmsetUtilities.event(in: line)
            let isSleepLine = event == .darkWake || event == .sleep

            if isAC {
                if lastChargedDate == nil || date > lastChargedDate! {
                    lastChargedDate = date
                    lastChargedPercent = pct
                }
            }

            if date >= cutoff && date <= now {
                samples.append(BatterySample(
                    date: date,
                    level: Double(pct) / 100.0,
                    charging: isAC,
                    isSleep: isSleepLine && !isAC
                ))
            }
        }

        return BatteryBackfillResult(
            samples: samples.sorted { $0.date < $1.date },
            lastChargedDate: lastChargedDate,
            lastChargedPercent: lastChargedPercent
        )
    }

    internal static func readBatteryFromPmsetLog(now: Date, hours: Double) -> BatteryBackfillResult {
        guard let str = PmsetUtilities.run(["-g", "log"]) else {
            return BatteryBackfillResult(samples: [])
        }
        return parsePmsetLog(str, now: now, hours: hours)
    }
}
