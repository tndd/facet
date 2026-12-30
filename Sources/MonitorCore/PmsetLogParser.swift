import Foundation

/// Shared `pmset` execution and log-line parsing utilities used by both `PowerlogReader` and `SleepDiagnostics`.
internal enum PmsetUtilities {
    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ newData: Data) {
            lock.lock()
            data = newData
            lock.unlock()
        }
        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    static func run(_ arguments: [String], timeout: TimeInterval = 12) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = arguments
        let pipe = Pipe()
        let finished = DispatchSemaphore(value: 0)
        let readDone = DispatchSemaphore(value: 0)
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { _ in finished.signal() }
        do {
            try proc.run()
        } catch {
            return nil
        }
        try? pipe.fileHandleForWriting.close()

        let readHandle = pipe.fileHandleForReading
        let readFD = readHandle.fileDescriptor
        let box = DataBox()
        DispatchQueue.global(qos: .utility).async {
            defer {
                try? readHandle.close()
                readDone.signal()
            }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let n = Darwin.read(readFD, &buffer, buffer.count)
                if n > 0 {
                    collected.append(contentsOf: buffer[0..<n])
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            box.set(collected)
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut { kill(proc.processIdentifier, SIGKILL) }
            _ = readDone.wait(timeout: .now() + 1.0)
            return nil
        }
        if readDone.wait(timeout: .now() + 2) == .timedOut {
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        return String(decoding: box.get(), as: UTF8.self)
    }

    enum Event {
        case sleep, darkWake, wake, request
    }

    // メッセージ内の DarkWake（予約や診断ログ）と実際のイベント種別を区別する。
    static func event(in line: Substring) -> Event? {
        guard line.count >= 26 else { return nil }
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

    /// Fast zero-allocation parser for `yyyy-MM-dd HH:mm:ss +ZZZZ` prefixes from `pmset -g log`.
    static func parseLogTimestamp(_ line: Substring) -> Date? {
        let utf8 = line.utf8
        guard utf8.count >= 25 else { return nil }
        var idx = utf8.startIndex
        func readDigits(_ n: Int) -> Int? {
            var val = 0
            for _ in 0..<n {
                guard idx < utf8.endIndex else { return nil }
                let b = utf8[idx]
                guard b >= 48 && b <= 57 else { return nil }
                val = val * 10 + Int(b - 48)
                idx = utf8.index(after: idx)
            }
            return val
        }
        func expect(_ byte: UInt8) -> Bool {
            guard idx < utf8.endIndex, utf8[idx] == byte else { return false }
            idx = utf8.index(after: idx)
            return true
        }
        guard let year = readDigits(4), expect(45), // '-'
              let month = readDigits(2), expect(45),
              let day = readDigits(2), expect(32), // ' '
              let hour = readDigits(2), expect(58), // ':'
              let minute = readDigits(2), expect(58),
              let second = readDigits(2), expect(32),
              idx < utf8.endIndex else { return nil }
        let signByte = utf8[idx]
        guard signByte == 43 || signByte == 45 else { return nil } // '+' or '-'
        let sign = signByte == 43 ? 1 : -1
        idx = utf8.index(after: idx)
        guard let tzH = readDigits(2), let tzM = readDigits(2) else { return nil }
        guard (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second),
              (0...23).contains(tzH), (0...59).contains(tzM) else { return nil }

        var tmVal = tm()
        tmVal.tm_year = Int32(year - 1900)
        tmVal.tm_mon = Int32(month - 1)
        tmVal.tm_mday = Int32(day)
        tmVal.tm_hour = Int32(hour)
        tmVal.tm_min = Int32(minute)
        tmVal.tm_sec = Int32(second)
        let utc = timegm(&tmVal)
        let tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
        return Date(timeIntervalSince1970: TimeInterval(utc - tzOffsetSeconds))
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

        var samples: [BatterySample] = []
        var lastChargedDate: Date?
        var lastChargedPercent: Int?

        for line in output.split(separator: "\n") {
            guard line.count >= 26, line.contains("Charge:") else { continue }
            guard let date = PmsetUtilities.parseLogTimestamp(line),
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
