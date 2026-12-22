import Foundation

/// One process currently holding a sleep-preventing power assertion (`pmset -g assertions`).
public struct SleepPreventer: Equatable, Sendable, Identifiable {
    public let processName: String
    public let assertionType: String
    public let reason: String?
    public let heldSeconds: Int?
    public var id: String { "\(processName)|\(assertionType)|\(reason ?? "")" }

    public init(processName: String, assertionType: String, reason: String?, heldSeconds: Int?) {
        self.processName = processName
        self.assertionType = assertionType
        self.reason = reason
        self.heldSeconds = heldSeconds
    }

    /// True for normal OS assertions that always exist while the display is actively on (e.g. `powerd`).
    public var isSystemDisplayAwakeNoise: Bool {
        if processName == "powerd",
           let r = reason?.lowercased(),
           r.contains("prevent sleep while display is on") {
            return true
        }
        return false
    }
}

/// One battery sleep stretch: from entering sleep to the next full wake.
/// DarkWakes inside the stretch do not split it.
public struct SleepInterval: Equatable, Sendable {
    public let start: Date
    public let end: Date
    public let startPercent: Int
    public let endPercent: Int

    public init(start: Date, end: Date, startPercent: Int, endPercent: Int) {
        self.start = start
        self.end = end
        self.startPercent = startPercent
        self.endPercent = endPercent
    }

    public var durationHours: Double { end.timeIntervalSince(start) / 3600.0 }
    public var drainPercent: Int { startPercent - endPercent }
    public var drainPerHour: Double {
        durationHours > 0 ? Double(drainPercent) / durationHours : 0
    }
}

/// Tallies extracted from `pmset -g log` over a window: how often the machine
/// dark-woke, why, and who asked it to wake.
public struct SleepLogSummary: Equatable, Sendable {
    public let darkWakeCount: Int
    public let fullWakeCount: Int
    /// (label, count), most frequent first.
    public let darkWakeReasons: [(label: String, count: Int)]
    /// (process name, count), most frequent first.
    public let wakeRequesters: [(process: String, count: Int)]
    /// Battery sleep stretches of at least 30 minutes, oldest first.
    public let intervals: [SleepInterval]

    public init(
        darkWakeCount: Int,
        fullWakeCount: Int,
        darkWakeReasons: [(label: String, count: Int)],
        wakeRequesters: [(process: String, count: Int)],
        intervals: [SleepInterval] = []
    ) {
        self.darkWakeCount = darkWakeCount
        self.fullWakeCount = fullWakeCount
        self.darkWakeReasons = darkWakeReasons
        self.wakeRequesters = wakeRequesters
        self.intervals = intervals
    }

    public static func == (lhs: SleepLogSummary, rhs: SleepLogSummary) -> Bool {
        lhs.darkWakeCount == rhs.darkWakeCount
            && lhs.fullWakeCount == rhs.fullWakeCount
            && lhs.darkWakeReasons.map { "\($0.label)|\($0.count)" } == rhs.darkWakeReasons.map { "\($0.label)|\($0.count)" }
            && lhs.wakeRequesters.map { "\($0.process)|\($0.count)" } == rhs.wakeRequesters.map { "\($0.process)|\($0.count)" }
            && lhs.intervals == rhs.intervals
    }
}

/// Reads the two pmset views the battery story needs: who is preventing sleep
/// right now (assertions, cheap) and what woke the machine overnight (log, heavy —
/// call on demand only).
public enum SleepDiagnostics {

    // MARK: - Assertions (current preventers)

    public static func readPreventers() -> [SleepPreventer] {
        guard let out = runPmset(["-g", "assertions"]) else { return [] }
        return parseAssertions(out)
    }

    /// Current sleep preventers excluding normal display-on OS assertions (e.g. `powerd`).
    public static func readActionablePreventers() -> [SleepPreventer] {
        readPreventers().filter { !$0.isSystemDisplayAwakeNoise }
    }

    /// Parses the "Listed by owning process:" section of `pmset -g assertions`,
    /// keeping only assertions that can hold the machine (or its display) awake.
    public static func parseAssertions(_ output: String) -> [SleepPreventer] {
        let keepingTypes: Set<String> = [
            "PreventUserIdleSystemSleep", "PreventSystemSleep", "PreventUserIdleDisplaySleep",
            "NoDisplaySleepAssertion",
        ]
        var result: [SleepPreventer] = []
        var inOwnerSection = false
        for rawLine in output.split(separator: "\n") {
            let line = String(rawLine)
            if line.contains("Listed by owning process:") { inOwnerSection = true; continue }
            if line.contains("No kernel assertions") || line.contains("Kernel Assertions") { inOwnerSection = false }
            guard inOwnerSection else { continue }

            // pid 509(powerd): [0x000732200001a2a3] 00:34:00 PreventUserIdleSystemSleep named: "Powerd - ..."
            guard let pidRange = line.range(of: "pid "),
                  let openParen = line.range(of: "(", range: pidRange.upperBound..<line.endIndex),
                  let closeParen = line.range(of: ")", range: openParen.upperBound..<line.endIndex)
            else { continue }
            let processName = String(line[openParen.upperBound..<closeParen.lowerBound])
            let rest = String(line[closeParen.upperBound...])
            let tokens = rest.split(separator: " ").map(String.init)
            // tokens: [":", "[0x...]", "HH:MM:SS", "AssertionType", ...]
            guard tokens.count >= 4 else { continue }
            let held = parseClockDuration(tokens[2])
            let type = tokens[3]
            guard keepingTypes.contains(type) else { continue }
            var reason: String?
            if let namedRange = line.range(of: "named: \"") {
                let tail = line[namedRange.upperBound...]
                if let end = tail.firstIndex(of: "\"") {
                    reason = String(tail[..<end])
                }
            }
            result.append(SleepPreventer(
                processName: processName, assertionType: type, reason: reason, heldSeconds: held
            ))
        }
        return result
    }

    private static func parseClockDuration(_ token: String) -> Int? {
        let parts = token.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }

    // MARK: - Log (wake history)

    public static func readLogSummary(now: Date = Date(), hours: Double = 24.0) -> SleepLogSummary? {
        guard let out = runPmset(["-g", "log"]) else { return nil }
        return parseLog(out, now: now, hours: hours)
    }

    public static func parseLog(_ output: String, now: Date = Date(), hours: Double = 24.0) -> SleepLogSummary {
        let cutoff = now.addingTimeInterval(-hours * 3600.0)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"

        var darkWakes = 0
        var fullWakes = 0
        var reasonCounts: [String: Int] = [:]
        var requesterCounts: [String: Int] = [:]
        var intervals: [SleepInterval] = []
        var openStart: (date: Date, percent: Int)?

        for rawLine in output.split(separator: "\n") {
            let line = String(rawLine)
            guard line.count >= 26 else { continue }
            guard let date = df.date(from: String(line.prefix(25))),
                  date >= cutoff, date <= now else { continue }

            let onBattery = line.contains("Using Batt") || line.contains("Using BATT")
            let isFullWakeLine: Bool
            if line.contains("DarkWake") {
                if line.contains("DarkWake to FullWake") {
                    fullWakes += 1
                    isFullWakeLine = true
                } else {
                    darkWakes += 1
                    reasonCounts[darkWakeReasonLabel(line), default: 0] += 1
                    isFullWakeLine = false
                }
            } else if line.contains("\tWake ") || line.contains(" Wake ") {
                isFullWakeLine = line.contains("Wake from") || line.contains("Wake:")
                if isFullWakeLine { fullWakes += 1 }
            } else {
                isFullWakeLine = false
            }

            // Sleep stretches: open at the first battery "Entering Sleep",
            // close at the next full wake on battery. Re-entries after a
            // DarkWake keep the original start; a stretch that ends on AC is
            // dropped because its end level includes charging.
            if line.contains("Entering Sleep") {
                if openStart == nil, onBattery, let pct = chargePercent(in: line) {
                    openStart = (date, pct)
                }
            } else if isFullWakeLine, let open = openStart {
                openStart = nil
                if onBattery, let pct = chargePercent(in: line) {
                    let interval = SleepInterval(start: open.date, end: date, startPercent: open.percent, endPercent: pct)
                    if interval.durationHours >= 0.5 {
                        intervals.append(interval)
                    }
                }
            }

            if line.contains("Wake Requests") {
                var rest = Substring(line)
                while let r = rest.range(of: "process=") {
                    let tail = rest[r.upperBound...]
                    let name = tail.prefix(while: { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" })
                    if !name.isEmpty { requesterCounts[String(name), default: 0] += 1 }
                    rest = tail
                }
            }
        }

        let reasons = reasonCounts
            .map { (label: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
        let requesters = requesterCounts
            .map { (process: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.process < $1.process }
        return SleepLogSummary(
            darkWakeCount: darkWakes,
            fullWakeCount: fullWakes,
            darkWakeReasons: Array(reasons.prefix(3)),
            wakeRequesters: Array(requesters.prefix(3)),
            intervals: intervals
        )
    }

    /// Extracts the integer after "Charge:" from a log line, if present.
    static func chargePercent(in line: String) -> Int? {
        guard let range = line.range(of: "Charge:") else { return nil }
        let after = line[range.upperBound...].drop(while: { $0 == " " })
        let digits = after.prefix(while: { $0.isNumber })
        guard let pct = Int(digits), (0...100).contains(pct) else { return nil }
        return pct
    }

    /// Turns the raw "due to ..." segment of a DarkWake line into a short label.
    /// The raw form names firmware queues (e.g. "NUB.SPMI0.SW3 nub-spmi0.0x02
    /// rtc/Maintenance"); what matters is the mechanism, so map the known ones
    /// and fall back to the first token.
    static func darkWakeReasonLabel(_ line: String) -> String {
        guard let dueRange = line.range(of: "due to ") else { return "不明" }
        var segment = String(line[dueRange.upperBound...])
        if let usingRange = segment.range(of: " Using ") {
            segment = String(segment[..<usingRange.lowerBound])
        }
        let lower = segment.lowercased()
        if lower.contains("rtc/maintenance") || lower.contains("sleepservice") { return "定期メンテナンス" }
        if lower.contains("wifibt") || lower.contains("bluetooth") { return "Bluetooth" }
        if lower.contains("aop.outboxnotempty") { return "通知 (AOP)" }
        if lower.contains("usb") { return "USB" }
        if lower.contains("lid") { return "蓋" }
        if lower.contains("useractivity") { return "ユーザー操作" }
        if lower.contains("notification") { return "通知" }
        let first = segment.split(separator: " ").first.map(String.init) ?? segment
        return first.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
    }

    // MARK: - Process

    private static func runPmset(_ arguments: [String]) -> String? {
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
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
