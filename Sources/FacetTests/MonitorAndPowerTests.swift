import Foundation
import MonitorCore
import AntiSleepCore

func runMonitorAndPowerTests() {
    runCommandRunnerTests()
    for hours in [12.0, 48.0] {
        let report = PowerlogReader.fixedBatteryReport(selected: IdleDrainReport(windowHours: hours),
            now: 172800, initialBacklight: false, events: [], points: [(86400, 80, false), (172800, 75, false)],
            rows: [], limit: 1) { ($0, nil) }
        check(report.windowHours == 24 && report.totalIdleHours == 24 && report.worstStretch?.drainPercent == 5,
              "選択期間と固定24時間の分離")
    }
    func shortSleep(_ samples: [(Double, Int, Bool)]) -> IdleStretch? {
        PowerlogReader.analyzeIdleStretches(screenOffIntervals: [(0, 1800)], batteryPoints: samples,
            coalitionRows: [], windowHours: 24) { ($0, nil) }.worstStretch
    }
    check(shortSleep([(0, 80, false), (1800, 79, false)])?.uncertainDrop == true, "整数丸めを保留")
    check(shortSleep([(0, 80, false), (900, 80, false), (1800, 76, false)])?.isAnomalous == false, "単発の補正を保留")
    check(shortSleep([(0, 80, false)])?.drainPercent == nil, "欠測を補完しない")
    check(shortSleep([(0, 80, false), (900, 78, false), (1800, 76, false)])?.isAnomalous == true, "継続する高消費を検出")
    // 5. MonitorCore live sampling + CPU math + Powerlog / Sleep Summary
    do {
        let c1 = CPUCounter(active: 100, idle: 300)
        let c2 = CPUCounter(active: 150, idle: 350)
        check(abs((c2.usage(since: c1) ?? 0) - 0.5) < 0.0001, "CPUCounter delta math accurate")
        let sampler = Sampler()
        _ = sampler.sample()
        let snap = sampler.sample()
        check(snap.memoryTotal > 0 && snap.memoryUsed > 0, "Live Mach memory stats readable")
        check(snap.memoryApp > 0 && snap.memoryWired > 0, "Memory app/wired breakdown readable")
        check(!snap.chipName.isEmpty, "Chip name readable")
        // 他に大きなプロセスがない CI でも、このプロセス自身が 16 MiB の集計閾値を超えるようにする。
        let procs = withExtendedLifetime(Data(repeating: 0x5a, count: 24 * 1024 * 1024)) {
            Sampler.topMemoryProcesses(limit: 4)
        }
        check(!procs.isEmpty && procs.count <= 4 && procs.allSatisfy { $0.bytes > 0 && !$0.name.isEmpty }, "メモリ上位のプロセスを取得できる")
        check(Set(procs.map(\.id)).count == procs.count && procs.map(\.bytes) == procs.map(\.bytes).sorted(by: >), "プロセスを重複なくメモリ使用量順に集計する")

        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // O(N+M) mergeBackfill deduplication & sleep-tag refinement
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("facet-test-bat-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let hist = BatteryHistory(url: tmpURL)
        hist.record(BatterySample(date: now.addingTimeInterval(-3600), level: 0.70, charging: false, isSleep: false))
        hist.mergeBackfill([
            BatterySample(date: now.addingTimeInterval(-3640), level: 0.70, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-7200), level: 0.75, charging: false, isSleep: true)
        ], now: now)
        check(hist.samples.count == 2 && hist.samples[1].isSleep == true, "mergeBackfill deduplicates within 90s and refines sleep tag")

        let mockSamples = [
            BatterySample(date: now.addingTimeInterval(-10 * 3600), level: 0.55, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-8 * 3600),  level: 0.54, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-6 * 3600),  level: 0.53, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-4 * 3600),  level: 0.52, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-1 * 3600),  level: 0.45, charging: false, isSleep: false)
        ]
        let filled = BatteryHistory.bucketsFilled(mockSamples, now: now)
        check(filled.count >= 20, "bucketsFilled interpolates smoothly across sleep DarkWake gaps")
        let summary = BatteryHistory.summarize(mockSamples, lastChargedDate: now.addingTimeInterval(-20 * 3600), lastChargedPercent: 80, now: now)
        check(summary.sleepDrainPercent == 10 && summary.sleepRatingLabel == "標準", "Sleep drain summary counts the drop up to the wake sample (-10%, not just sleep-tagged points)")

        let sparseSummary = BatteryHistory.summarize([
            BatterySample(date: now.addingTimeInterval(-9 * 3600), level: 1.00, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-1 * 3600), level: 0.90, charging: false, isSleep: false)
        ], now: now)
        check(sparseSummary.sleepDrainPercent == 10, "Sleep drain summary counts a sparse sleep run ending at the wake sample")

        let maskedSummary = BatteryHistory.summarize([
            BatterySample(date: now.addingTimeInterval(-20 * 3600), level: 0.80, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-13 * 3600), level: 0.79, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-12.5 * 3600), level: 0.79, charging: false, isSleep: false),
            BatterySample(date: now.addingTimeInterval(-6 * 3600), level: 0.79, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-2.5 * 3600), level: 0.78, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-2 * 3600), level: 0.73, charging: false, isSleep: false)
        ], now: now)
        check(maskedSummary.sleepDrainPercent == 6, "Sleep drain summary picks the largest drain, not the longest run")

        let blipSummary = BatteryHistory.summarize([
            BatterySample(date: now.addingTimeInterval(-5 * 3600), level: 1.00, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-4 * 3600), level: 0.95, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-3 * 3600), level: 0.945, charging: false, isSleep: false),
            BatterySample(date: now.addingTimeInterval(-2 * 3600), level: 0.94, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-1 * 3600), level: 0.90, charging: false, isSleep: true)
        ], now: now)
        check(blipSummary.sleepDrainPercent == 10, "Sleep drain summary bridges a single non-sleep point inside a night")

        let realWakeSummary = BatteryHistory.summarize([
            BatterySample(date: now.addingTimeInterval(-10 * 3600), level: 0.80, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-9 * 3600), level: 0.78, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-8 * 3600), level: 0.77, charging: false, isSleep: false),
            BatterySample(date: now.addingTimeInterval(-7 * 3600), level: 0.74, charging: false, isSleep: false),
            BatterySample(date: now.addingTimeInterval(-6 * 3600), level: 0.74, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-2 * 3600), level: 0.72, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-1 * 3600), level: 0.71, charging: false, isSleep: false)
        ], now: now)
        check(realWakeSummary.sleepDrainPercent == 3, "Sleep drain summary does not bridge a real wake")

        let samplePmset = """
        2026-12-04 20:06:24 +0900 DarkWake\tUsing BATT (Charge:53%) 15 secs
        2026-12-04 22:08:30 +0900 Sleep\tEntering Sleep Using Batt (Charge:52%) 3654 secs
        2026-12-04 23:00:00 +0900 Wake\tUsing AC (Charge:77%)
        """
        let refDate = ISO8601DateFormatter().date(from: "2026-12-05T05:00:00+09:00")!
        let parsed = PowerlogReader.parsePmsetLog(samplePmset, now: refDate, hours: 24)
        check(parsed.samples.count == 3 && parsed.lastChargedPercent == 77, "pmset log fallback parses battery & last AC charge")

        let liveBackfill = PowerlogReader.readBatteryBackfill()
        check(liveBackfill.screenOnHours.allSatisfy { (0...60).contains($0.minutes) }, "Screen-On hourly minutes stay within 0...60")

        let h0 = 1_800_000_000.0 - (1_800_000_000.0.truncatingRemainder(dividingBy: 3600.0))
        let blEvents: [PowerlogReader.BacklightEvent] = [
            .init(timestamp: h0 + 1800, active: true),
            .init(timestamp: h0 + 5400, active: false),
            .init(timestamp: h0 + 12600, active: true)
        ]
        let onIntervals = PowerlogReader.buildBacklightIntervals(
            events: blEvents,
            windowStart: h0,
            windowEnd: h0 + 14400,
            initialActive: false,
            wantActive: true
        )
        check(onIntervals.count == 2 && abs((onIntervals[0].1 - onIntervals[0].0) - 3600) < 0.01, "buildBacklightIntervals splits ON segments cleanly")
        let hourly = PowerlogReader.hourlyScreenOnBuckets(from: onIntervals, windowStart: h0, windowEnd: h0 + 14400)
        check(hourly.count == 3, "hourlyScreenOnBuckets produces 3 active clock hours")
        check(abs(hourly[0].minutes - 30.0) < 0.01 && abs(hourly[1].minutes - 30.0) < 0.01 && abs(hourly[2].minutes - 30.0) < 0.01, "hourlyScreenOnBuckets distributes minutes accurately across hour boundaries")

        let fmEvents: [PowerlogReader.FrontmostEvent] = [
            .init(timestamp: h0 + 1800, bundleID: "dev.arch.browser"),
            .init(timestamp: h0 + 4800, bundleID: "dev.zed.Zed"),
            .init(timestamp: h0 + 5400, bundleID: "com.apple.loginwindow"),
            .init(timestamp: h0 + 12600, bundleID: "dev.arch.browser")
        ]
        let fgMap = PowerlogReader.foregroundSecondsByBundle(
            events: fmEvents,
            screenOnIntervals: onIntervals,
            windowStart: h0,
            windowEnd: h0 + 14400,
            initialBundle: "com.apple.loginwindow"
        )
        check(abs((fgMap["dev.arch.browser"] ?? 0) - 4800.0) < 0.01, "Foreground usage sums Arch across active segments (50m + 30m = 80m)")
        check(abs((fgMap["dev.zed.Zed"] ?? 0) - 600.0) < 0.01, "Foreground usage captures Zed 10m before screen off")
        check(fgMap["com.apple.loginwindow"] == nil, "Foreground usage excludes loginwindow")

        let normSshd = PowerlogReader.normalizeProcessKey(bundleID: nil, launchdName: "com.openssh.sshd.44728784-9B61-4E59-A051-6612537802CD")
        check(normSshd?.key == "com.openssh.sshd" && normSshd?.bundleID == nil, "normalizeProcessKey collapses UUID-suffixed sshd jobs")
        let normApp = PowerlogReader.normalizeProcessKey(bundleID: nil, launchdName: "application.dev.arch.browser.19179264.19179274")
        check(normApp?.key == "dev.arch.browser" && normApp?.bundleID == "dev.arch.browser", "normalizeProcessKey extracts bundle ID from launchd application prefix")

        let offIntervals = PowerlogReader.buildBacklightIntervals(
            events: blEvents,
            windowStart: h0,
            windowEnd: h0 + 14400,
            initialActive: false,
            wantActive: false
        )
        let batPts: [(ts: Double, level: Int, charging: Bool)] = [
            (h0 + 5300, 70, false),
            (h0 + 12600, 62, false)
        ]
        let coalRows: [PowerlogReader.CoalitionIntervalRow] = [
            .init(start: h0 + 1800, end: h0 + 5400, bundleID: "dev.zed.Zed", launchdName: nil, energyJoules: 400, gpuJoules: 5, cpuSeconds: 200, idleWakeups: 100),
            .init(start: h0 + 5400, end: h0 + 12600, bundleID: "dev.arch.browser", launchdName: nil, energyJoules: 320, gpuJoules: 20, cpuSeconds: 450, idleWakeups: 25000),
            .init(start: h0 + 5400, end: h0 + 12600, bundleID: nil, launchdName: "com.openssh.sshd.44728784-9B61-4E59-A051-6612537802CD", energyJoules: 80, gpuJoules: 0, cpuSeconds: 90, idleWakeups: 50)
        ]
        let idleReport = PowerlogReader.analyzeIdleStretches(
            screenOffIntervals: offIntervals,
            batteryPoints: batPts,
            coalitionRows: coalRows,
            windowHours: 24.0
        ) { key in (key, nil) }
        check(idleReport.hasAnomaly, "Idle report flags anomalous drain stretch")
        check(idleReport.stretches.count == 2 && idleReport.stretches[0].drainPercent == 8 && idleReport.worstStretch?.drainPercent == 8, "Idle report captures 2h -8% display-off stretch (newest first)")
        check(idleReport.culprits.first?.bundleID == "dev.arch.browser" && idleReport.culprits.first?.tag == "CPU復帰多数", "Idle report identifies runaway Arch browser as top culprit")
        check(idleReport.culprits.contains(where: { $0.id == "com.openssh.sshd" }), "Idle report also includes non-BundleId background daemons")

        let shortIdle = PowerlogReader.analyzeIdleStretches(
            screenOffIntervals: [(h0, h0 + 900)],
            batteryPoints: batPts,
            coalitionRows: coalRows,
            windowHours: 24.0
        ) { ($0, nil) }
        check(shortIdle.stretches.isEmpty && !shortIdle.hasAnomaly, "Idle report ignores display-off stretches shorter than 30 minutes")

        // AC-powered overnight sleep with sparse BatteryUI (>300s before screen-off) must NOT be flagged as battery drain
        let acOvernight = PowerlogReader.analyzeIdleStretches(
            screenOffIntervals: [(h0 + 3600, h0 + 14400)],
            batteryPoints: [(h0, 100, true)],
            coalitionRows: [
                .init(start: h0 + 4000, end: h0 + 12000, bundleID: "com.apple.backupd", launchdName: nil, energyJoules: 200, gpuJoules: 0, cpuSeconds: 120, idleWakeups: 500)
            ],
            windowHours: 24.0
        ) { ($0, nil) }
        check(acOvernight.stretches.isEmpty && !acOvernight.hasAnomaly, "AC sleep with sparse BatteryUI is not misclassified as battery drain")

        // Fractional sleep samples containing one exact whole integer still retain 0.1% resolution
        let fractionalSummary = BatteryHistory.summarize([
            BatterySample(date: now.addingTimeInterval(-3600), level: 0.804, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-2400), level: 0.800, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-1200), level: 0.793, charging: false, isSleep: true),
            BatterySample(date: now.addingTimeInterval(-60),   level: 0.786, charging: false, isSleep: false)
        ], now: now)
        check(fractionalSummary.sleepRatingLabel == "やや高め", "Fractional precision detection uses contains (not allSatisfy)")

        let rateFg: [String: [(Double, Double)]] = [
            "dev.arch.browser": [(h0, h0 + 600)],
            "app.zen-browser.zen": [(h0 + 600, h0 + 1200)],
            "com.apple.Safari": [(h0 + 1200, h0 + 1260)]
        ]
        let rateRows: [PowerlogReader.CoalitionIntervalRow] = [
            .init(start: h0, end: h0 + 600, bundleID: "dev.arch.browser", launchdName: nil, energyJoules: 120, gpuJoules: 10, cpuSeconds: 180, idleWakeups: 10),
            .init(start: h0 + 600, end: h0 + 3600, bundleID: "dev.arch.browser", launchdName: nil, energyJoules: 600, gpuJoules: 0, cpuSeconds: 600, idleWakeups: 10),
            .init(start: h0 + 600, end: h0 + 1200, bundleID: "app.zen-browser.zen", launchdName: nil, energyJoules: 60, gpuJoules: 5, cpuSeconds: 90, idleWakeups: 10),
            .init(start: h0 + 1200, end: h0 + 1260, bundleID: "com.apple.Safari", launchdName: nil, energyJoules: 60, gpuJoules: 0, cpuSeconds: 40, idleWakeups: 10)
        ]
        let rates = PowerlogReader.computeForegroundPowerRates(
            foregroundIntervalsByBundle: rateFg,
            coalitionRows: rateRows,
            minForegroundSeconds: 180.0
        ) { ($0, nil) }
        check(rates.count == 2, "Foreground power rates exclude short (<3m) cold-launch bursts")
        check(rates[0].bundleID == "dev.arch.browser" && abs(rates[0].watts - 0.20) < 0.001, "Foreground power rate isolates foreground draw (0.20 W) without background inflation")
        check(rates[1].bundleID == "app.zen-browser.zen" && abs(rates[1].watts - 0.10) < 0.001, "Foreground power rate ranks heavier app ahead of more efficient app")
        check(rates[0].isBrowser && rates[1].isBrowser && !AppPowerRateItem.isBrowserBundleID("dev.zed.Zed"), "Browser bundle ID detection identifies browsers accurately")
        check(abs((rates[0].batteryPercentPerHour(capacityWh: 50.0) ?? 0) - 0.4) < 0.001, "Battery %/hr conversion computes (W / Wh) * 100")

        var slopePts: [(ts: Double, level: Double, charging: Bool)] = []
        let slopeNow = Date(timeIntervalSince1970: 1_800_000_000)
        for day in 1...8 {
            let baseTs = slopeNow.timeIntervalSince1970 - Double(day) * 86_400.0
            for step in 0...12 {
                let t = baseTs + Double(step) * 300.0
                let lvl = 80.0 - (6.0 * (Double(step) * 300.0 / 3600.0))
                slopePts.append((ts: t, level: lvl, charging: false))
            }
        }
        let latestStart = slopeNow.timeIntervalSince1970 - 3600.0
        for step in 0...12 {
            let t = latestStart + Double(step) * 300.0
            let lvl = 60.0 - (12.0 * (Double(step) * 300.0 / 3600.0))
            slopePts.append((ts: t, level: lvl, charging: false))
        }
        let slopeStats = PowerlogReader.computeDrainSlopeStats(points: slopePts, now: slopeNow)
        check(abs((slopeStats.recentRatePerHour ?? 0) - 12.0) < 0.1, "OLS drain slope accurately measures 12.0%/hr recent active discharge")
        check(abs((slopeStats.baselineMedian ?? 0) - 6.0) < 0.2, "30-day baseline median accurately reflects 6.0%/hr normal usage")
        check(slopeStats.rating == .high && (slopeStats.deltaPercentVsMedian ?? 0) >= 90, "2x baseline drain slope is rated .high with ~+100% delta")
        check(slopeStats.isLiveSession, "Session ending at now is flagged as live discharging")
        check(slopeStats.localSlope(for: Date(timeIntervalSince1970: latestStart + 900)) != nil, "Local 15-min slot slope is populated for 24h chart hover")

        let liveSnap = PowerlogReader.readDashboardSnapshot(energyHours: 24.0) { ($0, nil) }
        check(liveSnap.idleReport.windowHours == 24.0, "Live dashboard snapshot returns valid idle report")
    }

    // 6. AntiSleepCore parser & switch state machine
    do {
        check(SleepSettingParser.parse(" SleepDisabled        1\n") == true, "Parses SleepDisabled 1")
        check(SleepSettingParser.parse(" SleepDisabled        0\n") == false, "Parses SleepDisabled 0")

        final class MockBackend: PowerBackend {
            var idle = false
            var sleepDisabled = false
            var recovery = false
            func acquireIdleAssertion() -> Bool { idle = true; return true }
            func releaseIdleAssertion() -> Bool { idle = false; return true }
            func conflictingAppIsRunning() -> Bool { false }
            func readSleepDisabled() -> Bool? { sleepDisabled }
            func armRecovery(restoring original: Bool) -> Bool { recovery = true; return true }
            func disarmRecovery() -> Bool { recovery = false; return true }
            func setSleepDisabled(_ disabled: Bool) -> Bool { sleepDisabled = disabled; return true }
            func lidIsClosed() -> Bool? { false }
            func turnDisplaysOff() -> Bool { true }
        }
        let backend = MockBackend()
        let sw = ProtectionSwitch { ProtectionSession(backend: backend) }
        let sOn = sw.setEnabled(true)
        check(sOn.confirmedFull && backend.sleepDisabled && backend.idle, "ProtectionSwitch ON activates idle & lid protection")
        let sOff = sw.setEnabled(false)
        check(!sOff.enabled && !backend.sleepDisabled && !backend.idle && !backend.recovery, "ProtectionSwitch OFF restores clean state")

        // Failed stop must NOT re-enable protection via reconcile()
        final class FailingDisarmBackend: PowerBackend {
            var idle = false
            var sleepDisabled = false
            var acquireCount = 0
            func acquireIdleAssertion() -> Bool { acquireCount += 1; idle = true; return true }
            func releaseIdleAssertion() -> Bool { idle = false; return true }
            func conflictingAppIsRunning() -> Bool { false }
            func readSleepDisabled() -> Bool? { sleepDisabled }
            func armRecovery(restoring original: Bool) -> Bool { true }
            func disarmRecovery() -> Bool { false }
            func setSleepDisabled(_ disabled: Bool) -> Bool { sleepDisabled = disabled; return true }
            func lidIsClosed() -> Bool? { false }
            func turnDisplaysOff() -> Bool { true }
        }
        let failBackend = FailingDisarmBackend()
        let failSwitch = ProtectionSwitch { ProtectionSession(backend: failBackend) }
        _ = failSwitch.setEnabled(true)
        let acquiresBeforeOff = failBackend.acquireCount
        let failedOff = failSwitch.setEnabled(false)
        check(!failedOff.enabled && failedOff.restoreFailed && !failBackend.idle && failBackend.acquireCount == acquiresBeforeOff,
              "ProtectionSwitch OFF does not re-arm protection when stop() fails")

        // Transient SleepDisabled restore failure must release idle assertion, keep recovery armed,
        // preserve `original = false` across retry, and successfully restore on subsequent OFF.
        final class TransientRestoreFailureBackend: PowerBackend {
            var idle = false
            var sleepDisabled = false
            var recovery = false
            var failRestoreOnce = true
            func acquireIdleAssertion() -> Bool { idle = true; return true }
            func releaseIdleAssertion() -> Bool { idle = false; return true }
            func conflictingAppIsRunning() -> Bool { false }
            func readSleepDisabled() -> Bool? { sleepDisabled }
            func armRecovery(restoring original: Bool) -> Bool { recovery = true; return true }
            func disarmRecovery() -> Bool { recovery = false; return true }
            func setSleepDisabled(_ disabled: Bool) -> Bool {
                if !disabled && failRestoreOnce {
                    failRestoreOnce = false
                    return false
                }
                sleepDisabled = disabled
                return true
            }
            func lidIsClosed() -> Bool? { false }
            func turnDisplaysOff() -> Bool { true }
        }
        let trBackend = TransientRestoreFailureBackend()
        let trSwitch = ProtectionSwitch { ProtectionSession(backend: trBackend) }
        _ = trSwitch.setEnabled(true)
        let firstOff = trSwitch.setEnabled(false)
        check(!firstOff.enabled && firstOff.restoreFailed && !trBackend.idle && trBackend.recovery && trBackend.sleepDisabled,
              "Transient SleepDisabled restore failure releases idle assertion while keeping recovery armed")
        // Retry ON -> OFF: must reuse preserved session (original == false), not learn SleepDisabled=1 as original.
        _ = trSwitch.setEnabled(true)
        let secondOff = trSwitch.setEnabled(false)
        check(!secondOff.enabled && !secondOff.restoreFailed && !trBackend.sleepDisabled && !trBackend.idle && !trBackend.recovery,
              "Retrying ON->OFF after restore failure restores original SleepDisabled=0 without permanent lock-in")

        // Backward clock step in BatteryHistory must still throttle neighbor samples within 60s.
        let tmpHist = FileManager.default.temporaryDirectory.appendingPathComponent("facet-bh-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpHist) }
        let bh = BatteryHistory(url: tmpHist)
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        bh.record(BatterySample(date: baseDate, level: 0.80, charging: false, isSleep: false))
        // Clock rolls back 10 minutes and samples arrive every 2 seconds
        for i in 0..<10 {
            bh.record(BatterySample(date: baseDate.addingTimeInterval(-600 + Double(i * 2)), level: 0.79, charging: false, isSleep: false))
        }
        check(bh.samples.count == 2, "BatteryHistory throttles 2s live samples around insertion point after backward clock step")
    }

    // 7. SleepDiagnostics parsers (pmset assertions & log)
    do {
        let assertionsSample = """
        2026-12-21 13:03:10 +0900
        Assertion status system-wide:
           PreventUserIdleSystemSleep     1
        Listed by owning process:
           pid 558(bluetoothd): [0x00073b7f0001a4a7] 00:00:09 PreventUserIdleSystemSleep named: "com.apple.BTStack"
           pid 612(Google Chrome Helper (Renderer)): [0x00073b7f0001a501] 00:02:10 PreventUserIdleDisplaySleep named: "Playing video"
           pid 612(Google Chrome Helper (Renderer)): [0x00073b7f0001a502] 00:01:05 PreventUserIdleDisplaySleep named: "Playing video"
           pid 509(powerd): [0x000732200001a2a3] 00:40:07 PreventUserIdleSystemSleep named: "Powerd - Prevent sleep while display is on"
           pid 566(WindowServer): [0x0006a8ea0009a677] 00:00:00 UserIsActive named: "com.apple.iohideventsystem.queue.tickle"
        No kernel assertions.
        """
        let preventers = SleepDiagnostics.parseAssertions(assertionsSample)
        check(preventers.count == 4, "assertions parser keeps sleep-preventing assertions including parenthesized process names")
        check(preventers[1].processName == "Google Chrome Helper (Renderer)" && preventers[1].id != preventers[2].id, "parenthesized process names parse cleanly with unique assertion IDs")
        check(preventers.first?.processName == "bluetoothd" && preventers.first?.heldSeconds == 9, "assertions parser reads process & held duration")
        check(preventers.last?.reason == "Powerd - Prevent sleep while display is on", "assertions parser reads named reason")
        check(preventers.last?.isSystemDisplayAwakeNoise == true && preventers.first?.isSystemDisplayAwakeNoise == false, "powerd display-on assertion is classified as system noise while real preventers remain actionable")

        let logNow = DateFormatter()
        logNow.locale = Locale(identifier: "en_US_POSIX")
        logNow.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let refNow = logNow.date(from: "2026-12-21 12:30:00 +0900")!
        let logSample = """
        2026-12-20 23:30:00 +0900 Sleep               Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=disabled Using Batt (Charge:71%) 3600 secs
        2026-12-21 00:52:06 +0900 DarkWake            DarkWake from Deep Idle [CDN] : due to NUB.SPMI0.SW3 nub-spmi0.0x02 rtc/Maintenance Using BATT (Charge:65%) 5 secs
        2026-12-21 01:52:06 +0900 DarkWake            DarkWake from Deep Idle [CDN] : due to NUB.SPMI0.SW3 nub-spmi0.0x02 rtc/Maintenance Using BATT (Charge:64%) 6 secs
        2026-12-21 02:41:54 +0900 DarkWake            DarkWake from Deep Idle [CDN] : due to smc.70070000 wifibt SMC.OutboxNotEmpty bluetooth-pcie/ Using BATT (Charge:64%) 6 secs
        2026-12-21 03:00:00 +0900 Wake Requests       [*process=powerd request=CSPNEvaluation deltaSecs=3653 wakeAt=2026-12-21 04:00:00] [process=dasd request=TimerPlugin deltaSecs=942 wakeAt=2026-12-21 03:15:00] [process=powerd request=UserWake deltaSecs=7200 wakeAt=2026-12-21 05:00:00]
        2026-12-21 08:51:51 +0900 Wake                Wake from Deep Idle [CDNVA] : due to smc.70070000 lid SMC.OutboxNotEmpty/HID Activity Using BATT (Charge:62%)
        2026-12-19 08:51:51 +0900 DarkWake            DarkWake from Deep Idle [CDN] : due to NUB.SPMI0.SW3 nub-spmi0.0x02 rtc/Maintenance Using BATT (Charge:50%) 5 secs
        """
        let summary = SleepDiagnostics.parseLog(logSample, now: refNow, hours: 24.0)
        check(summary.darkWakeCount == 3, "log parser counts DarkWakes inside the window only")
        check(summary.darkWakeReasons.first?.label == "定期メンテナンス" && summary.darkWakeReasons.first?.count == 2, "log parser labels RTC maintenance DarkWakes")
        check(summary.darkWakeReasons.last?.label == "Bluetooth", "log parser labels Bluetooth DarkWakes")
        check(summary.fullWakeCount == 1, "log parser counts full wakes")
        check(summary.wakeRequesters.count == 2 && summary.wakeRequesters.first?.process == "powerd", "log parser tallies wake requesters")
        check(summary.intervals.count == 1, "log parser builds one sleep interval across DarkWakes")
        if let iv = summary.intervals.first {
            check(iv.startPercent == 71 && iv.endPercent == 62 && iv.drainPercent == 9, "sleep interval drain is start minus end charge")
            check(abs(iv.durationHours - 9.36) < 0.01 && abs(iv.drainPerHour - 0.96) < 0.01, "sleep interval rate is drain per hour")
        }

        check(summary.intervals.first?.darkWakeReasons == ["定期メンテナンス": 2, "Bluetooth": 1], "一時起床の理由をスリープ区間単位で保持する")
        let transitions = """
        2026-12-21 04:00:00 +0900 Sleep Entering Sleep Using Batt (Charge:60%)
        2026-12-21 04:15:00 +0900 DarkWake DarkWake from Deep Idle due to Bluetooth Using AC (Charge:60%)
        2026-12-21 05:01:00 +0900 Wake Wake from Deep Idle Using BATT (Charge:60%)
        2026-12-21 06:00:00 +0900 Sleep Entering Sleep Using Batt (Charge:59%)
        2026-12-21 06:09:00 +0900 Assertions DarkWake activity
        2026-12-21 06:10:00 +0900 Wake Requests [process=powerd request=DarkWake]
        2026-12-21 07:00:00 +0900 Wake DarkWake to FullWake from Deep Idle Using BATT (Charge:58%)
        """
        let detail = SleepDiagnostics.parseLog(transitions, now: refNow)
        check(detail.fullWakeCount == 2 && detail.darkWakeCount == 1, "予約やログ中の文字列を一時起床に数えない")
        check(detail.intervals.count == 1 && detail.intervals.first?.darkWakeCount == 0, "途中給電を除外し前の区間の起床を引き継がない")
        check(PowerlogReader.parsePmsetLog(transitions, now: refNow).samples.last?.isSleep == false, "完全起床への遷移をスリープに含めない")

        let edges = PowerlogReader.analyzeIdleStretches(
            screenOffIntervals: [(0, 3600), (7200, 11000)],
            batteryPoints: [(0, 71, false), (3599, 69, false), (3700, 67, false), (7200, 62, false)],
            coalitionRows: [], windowHours: 12
        ) { ($0, nil) }
        check(edges.stretches.last?.drainPercent == 2, "画面復帰後に生じた消費を含めない")
        check(edges.stretches.first?.drainPercent == nil, "終了時の残量が不明なら消費ゼロとしない")

        let shortAndAC = """
        2026-12-21 09:00:00 +0900 Sleep               Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=disabled Using Batt (Charge:62%) 900 secs
        2026-12-21 09:15:00 +0900 Wake                Wake from Deep Idle [CDNVA] : due to smc.70070000 lid Using BATT (Charge:62%)
        2026-12-21 10:00:00 +0900 Sleep               Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=disabled Using Batt (Charge:62%) 3600 secs
        2026-12-21 11:00:00 +0900 Wake                Wake from Deep Idle [CDNVA] : due to Notification Using AC (Charge:75%)
        """
        let summary2 = SleepDiagnostics.parseLog(shortAndAC, now: refNow, hours: 24.0)
        check(summary2.intervals.isEmpty, "log parser drops short stretches and stretches ending on AC")
    }
}

func runCommandRunnerTests() {
    let ok = CommandRunner.run("/bin/sh", ["-c", "echo out; echo err >&2"])
    check(ok.status == 0 && ok.output.contains("out") && ok.output.contains("err"), "標準エラーを併合して回収")
    let split = CommandRunner.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], mergeStderr: false)
    check(split == CommandRunner.run("/bin/sh", ["-c", "echo out; exit 3"]) && split.status == 3, "標準エラーの除外と終了コード")
    let large = CommandRunner.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' a"])
    check(large.status == 0 && large.output.utf8.count == 300_000, "パイプ容量を超える出力を読み切る")
    check(CommandRunner.run("/nonexistent", []).status == CommandResult.launchFailed, "起動失敗")
    check(CommandRunner.run("/bin/sleep", ["5"], timeout: 0.2).status == CommandResult.timedOut, "時間切れで打ち切る")
}
