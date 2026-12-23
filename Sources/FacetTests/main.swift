import Foundation
import CoreGraphics
import FacetCore
import MonitorCore
import AntiSleepCore

var passed = 0
var failed = 0

func check(_ cond: Bool, _ msg: String) {
    if cond {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL: \(msg)\n", stderr)
    }
}

// 1. EikanaStateMachine tests
do {
    let sm = EikanaStateMachine()
    // Left Cmd quick tap -> eisu
    check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 1.0, maxTapDuration: 0.4) == nil, "Left Cmd press returns nil")
    check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 1.12, maxTapDuration: 0.4) == .eisu, "Left Cmd quick release -> eisu")

    // Right Cmd quick tap -> kana
    check(sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: true, otherModifiersPresent: false, now: 2.0, maxTapDuration: 0.4) == nil, "Right Cmd press returns nil")
    check(sm.handleFlagsChanged(keyCode: 54, commandFlagPresent: false, otherModifiersPresent: false, now: 2.10, maxTapDuration: 0.4) == .kana, "Right Cmd quick release -> kana")

    // Left Cmd + other key cancels tap
    _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 3.0, maxTapDuration: 0.4)
    sm.cancelCurrentTap()
    check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 3.1, maxTapDuration: 0.4) == nil, "Cmd+Key cancels tap")

    // Long hold (> 400ms) cancels tap
    _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 4.0, maxTapDuration: 0.4)
    check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 4.6, maxTapDuration: 0.4) == nil, "Long hold cancels tap")

    // Swapped Left/Right
    _ = sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: true, otherModifiersPresent: false, now: 5.0, maxTapDuration: 0.4, swapLeftRight: true)
    check(sm.handleFlagsChanged(keyCode: 55, commandFlagPresent: false, otherModifiersPresent: false, now: 5.05, maxTapDuration: 0.4, swapLeftRight: true) == .kana, "Swapped Left Cmd -> kana")
}

// 2. WindowResizeGeometry tests
do {
    let win = CGRect(x: 100, y: 100, width: 600, height: 400)
    check(ResizeAnchor.detect(cursor: CGPoint(x: 120, y: 120), in: win) == ResizeAnchor(horizontal: .left, vertical: .top), "Top-left zone detected")
    check(ResizeAnchor.detect(cursor: CGPoint(x: 680, y: 480), in: win) == ResizeAnchor(horizontal: .right, vertical: .bottom), "Bottom-right zone detected")
    check(ResizeAnchor.detect(cursor: CGPoint(x: 400, y: 300), in: win) == ResizeAnchor(horizontal: .right, vertical: .bottom), "Center zone defaults to bottom-right")

    let resizedTL = WindowResizeGeometry.resizedFrame(initial: win, anchor: ResizeAnchor(horizontal: .left, vertical: .top), delta: CGSize(width: 50, height: 40))
    check(resizedTL == CGRect(x: 150, y: 140, width: 550, height: 360), "Top-left drag shrinks preserving bottom-right")

    let clamped = WindowResizeGeometry.resizedFrame(initial: win, anchor: ResizeAnchor(horizontal: .left, vertical: .top), delta: CGSize(width: 900, height: 900))
    check(clamped.width == 180 && clamped.height == 120 && clamped.maxX == win.maxX && clamped.maxY == win.maxY, "Min size clamp keeps opposite edge fixed")
}

// 3. ScrollProcessor tests (LinearMouse 3 modes + Horizontal Spaces)
do {
    let sp = ScrollProcessor()
    var cfg = ScrollConfig()
    check(cfg.scrollUnitMode == .byLines && cfg.scrollLines == 3.0, "Default scroll mode is By Lines (3 lines)")

    // Trackpad events pass through unmodified
    let tp = sp.process(isContinuousTrackpad: true, deltaY: -5, deltaX: 12, now: 1.0, config: cfg)
    check(!tp.consumeEvent && tp.trigger == .none && tp.verticalDelta == -5 && tp.horizontalDelta == 12, "Trackpad passes through untouched")

    // Default By Lines mode: external mouse vertical inverted to -3 lines
    let mvLines = sp.process(isContinuousTrackpad: false, deltaY: 1, deltaX: 0, now: 1.1, config: cfg)
    check(!mvLines.consumeEvent && mvLines.unitMode == .byLines && mvLines.verticalDelta == -3.0, "By Lines mode produces -3 lines")

    // Gecko (Zen Browser / Firefox) automatically adapts By Lines -> crisp By Pixels (~24 px/line)
    check(ScrollProcessor.isGeckoBundleID("app.zen-browser.zen"), "Zen Browser detected as Gecko")
    check(ScrollProcessor.isGeckoBundleID("org.mozilla.firefox"), "Firefox detected as Gecko")
    check(!ScrollProcessor.isGeckoBundleID("com.apple.Safari"), "Safari not detected as Gecko")
    let mvGecko = sp.process(isContinuousTrackpad: false, deltaY: 1, deltaX: 0, now: 1.15, config: cfg, targetIsGecko: true)
    check(!mvGecko.consumeEvent && mvGecko.unitMode == .byPixels && mvGecko.verticalDelta == -72.0, "Gecko adapts 3 lines -> -72 px continuous")

    // By Pixels mode
    cfg.scrollUnitMode = .byPixels
    cfg.scrollPixels = 40.0
    let mvPx = sp.process(isContinuousTrackpad: false, deltaY: 1, deltaX: 0, now: 1.2, config: cfg)
    check(!mvPx.consumeEvent && mvPx.unitMode == .byPixels && mvPx.verticalDelta == -40.0, "By Pixels mode produces -40 px")

    // Multiplier mode
    cfg.scrollUnitMode = .multiplier
    cfg.mouseScrollSpeed = 2.0
    let mvMul = sp.process(isContinuousTrackpad: false, deltaY: 2, deltaX: 0, now: 1.3, config: cfg)
    check(!mvMul.consumeEvent && mvMul.unitMode == .multiplier && mvMul.verticalDelta == -4.0, "Multiplier mode scales delta")

    // External mouse horizontal triggers Space switch & debounces subsequent ticks
    let h1 = sp.process(isContinuousTrackpad: false, deltaY: 0, deltaX: -1, now: 2.0, config: cfg)
    check(h1.consumeEvent && h1.trigger == .switchSpaceRight, "Horizontal tilt triggers Space Right")
    let h2 = sp.process(isContinuousTrackpad: false, deltaY: 0, deltaX: -1, now: 2.1, config: cfg)
    check(h2.consumeEvent && h2.trigger == .none, "Horizontal tilt debounced inside cooldown")
    let h3 = sp.process(isContinuousTrackpad: false, deltaY: 0, deltaX: 1, now: 2.5, config: cfg)
    check(h3.consumeEvent && h3.trigger == .switchSpaceLeft, "Horizontal tilt fires again after cooldown")
}

// 4. AppConfig Codable & Defaults tests
do {
    let def = AppConfig()
    check(def.keyBindings.count == 4, "Default 4 key bindings (F4, F6, F7, F9)")
    let encoded = try JSONEncoder().encode(def)
    let decoded = try JSONDecoder().decode(AppConfig.self, from: encoded)
    check(decoded == def, "AppConfig round-trips cleanly via JSON")
}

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
    let procs = Sampler.topMemoryProcesses(limit: 4)
    check(!procs.isEmpty && procs[0].bytes > 0, "Top memory processes grouped and readable")

    // Sleep-filled 15-min buckets & sleep drain summary
    let now = Date(timeIntervalSince1970: 1_800_000_000)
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

    // Sparse sleep: a single sleep-tagged sample, then the wake observation hours later.
    // The whole drop sits between them and must still be counted.
    let sparseSummary = BatteryHistory.summarize([
        BatterySample(date: now.addingTimeInterval(-9 * 3600), level: 1.00, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-1 * 3600), level: 0.90, charging: false, isSleep: false)
    ], now: now)
    check(sparseSummary.sleepDrainPercent == 10, "Sleep drain summary counts a sparse sleep run ending at the wake sample")

    // Selection is by drain, not duration: a long mild run must not mask a shorter heavy one.
    let maskedSummary = BatteryHistory.summarize([
        BatterySample(date: now.addingTimeInterval(-20 * 3600), level: 0.80, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-13 * 3600), level: 0.79, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-12.5 * 3600), level: 0.79, charging: false, isSleep: false),
        BatterySample(date: now.addingTimeInterval(-6 * 3600), level: 0.79, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-2.5 * 3600), level: 0.78, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-2 * 3600), level: 0.73, charging: false, isSleep: false)
    ], now: now)
    check(maskedSummary.sleepDrainPercent == 6, "Sleep drain summary picks the largest drain, not the longest run")

    // A single non-sleep point inside one night (an hour bucket with a brief
    // screen-on, per the Powerlog tagging) must not split the night: the total
    // drop is 100 -> 90 = 10%, not the largest fragment.
    let blipSummary = BatteryHistory.summarize([
        BatterySample(date: now.addingTimeInterval(-5 * 3600), level: 1.00, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-4 * 3600), level: 0.95, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-3 * 3600), level: 0.945, charging: false, isSleep: false),
        BatterySample(date: now.addingTimeInterval(-2 * 3600), level: 0.94, charging: false, isSleep: true),
        BatterySample(date: now.addingTimeInterval(-1 * 3600), level: 0.90, charging: false, isSleep: true)
    ], now: now)
    check(blipSummary.sleepDrainPercent == 10, "Sleep drain summary bridges a single non-sleep point inside a night")

    // A real wake (several awake samples in a row) still splits the night:
    // the summary reports the largest single stretch (3%), not the whole span (9%).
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

    // pmset -g log fallback parser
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

    // Backlight interval splitting & hourly screen-on bucketing
    let h0 = 1_800_000_000.0 - (1_800_000_000.0.truncatingRemainder(dividingBy: 3600.0)) // exact clock hour
    let blEvents: [PowerlogReader.BacklightEvent] = [
        .init(timestamp: h0 + 1800, active: true),  // 00:30 screen ON
        .init(timestamp: h0 + 5400, active: false), // 01:30 screen OFF (60 min total across 2 hours)
        .init(timestamp: h0 + 12600, active: true)  // 03:30 screen ON (2h idle stretch 01:30-03:30)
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

    // Foreground screen-on usage: FrontmostApp x Backlight=1 (excludes screen-off and loginwindow)
    let fmEvents: [PowerlogReader.FrontmostEvent] = [
        .init(timestamp: h0 + 1800, bundleID: "dev.arch.browser"),
        .init(timestamp: h0 + 4800, bundleID: "dev.zed.Zed"),       // 01:20 switch to Zed (10m before screen off)
        .init(timestamp: h0 + 5400, bundleID: "com.apple.loginwindow"),
        .init(timestamp: h0 + 12600, bundleID: "dev.arch.browser")  // 03:30 back to Arch for 30m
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

    // LaunchdName normalization (UUID stripping & application.<bundle> extraction)
    let normSshd = PowerlogReader.normalizeProcessKey(bundleID: nil, launchdName: "com.openssh.sshd.44728784-9B61-4E59-A051-6612537802CD")
    check(normSshd?.key == "com.openssh.sshd" && normSshd?.bundleID == nil, "normalizeProcessKey collapses UUID-suffixed sshd jobs")
    let normApp = PowerlogReader.normalizeProcessKey(bundleID: nil, launchdName: "application.dev.arch.browser.19179264.19179274")
    check(normApp?.key == "dev.arch.browser" && normApp?.bundleID == "dev.arch.browser", "normalizeProcessKey extracts bundle ID from launchd application prefix")

    // Idle culprit analysis: detects runaway app during display-off stretch even without Entering Sleep
    let offIntervals = PowerlogReader.buildBacklightIntervals(
        events: blEvents,
        windowStart: h0,
        windowEnd: h0 + 14400,
        initialActive: false,
        wantActive: false
    )
    let batPts: [(ts: Double, level: Int, charging: Bool)] = [
        (h0 + 5300, 70, false),
        (h0 + 12600, 62, false) // -8% over 2h display-off
    ]
    let coalRows: [PowerlogReader.CoalitionIntervalRow] = [
        // Active interval (should NOT count toward idle drain)
        .init(start: h0 + 1800, end: h0 + 5400, bundleID: "dev.zed.Zed", launchdName: nil, energyJoules: 400, gpuJoules: 5, cpuSeconds: 200, idleWakeups: 100),
        // Runaway browser during display-off 01:30 -> 03:30
        .init(start: h0 + 5400, end: h0 + 12600, bundleID: "dev.arch.browser", launchdName: nil, energyJoules: 320, gpuJoules: 20, cpuSeconds: 450, idleWakeups: 25000),
        // Background sshd with UUID suffix during same display-off stretch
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
    check(idleReport.culprits.first?.bundleID == "dev.arch.browser" && idleReport.culprits.first?.tag == "起床回数多", "Idle report identifies runaway Arch browser as top culprit")
    check(idleReport.culprits.contains(where: { $0.id == "com.openssh.sshd" }), "Idle report also includes non-BundleId background daemons")

    // Short display-off stretches (< 30 min) are ignored
    let shortIdle = PowerlogReader.analyzeIdleStretches(
        screenOffIntervals: [(h0, h0 + 900)],
        batteryPoints: batPts,
        coalitionRows: coalRows,
        windowHours: 24.0
    ) { ($0, nil) }
    check(shortIdle.stretches.isEmpty && !shortIdle.hasAnomaly, "Idle report ignores display-off stretches shorter than 30 minutes")

    // Foreground power rate (W): separates active foreground draw from background draw and enforces 3-min minimum
    let rateFg: [String: [(Double, Double)]] = [
        "dev.arch.browser": [(h0, h0 + 600)],        // 10 min foreground
        "app.zen-browser.zen": [(h0 + 600, h0 + 1200)], // 10 min foreground
        "com.apple.Safari": [(h0 + 1200, h0 + 1260)] // 1 min (< 3 min -> filtered out)
    ]
    let rateRows: [PowerlogReader.CoalitionIntervalRow] = [
        // Arch: 120 J during its 600s foreground (= 0.20 W), PLUS 600 J later while in background (must NOT inflate W!)
        .init(start: h0, end: h0 + 600, bundleID: "dev.arch.browser", launchdName: nil, energyJoules: 120, gpuJoules: 10, cpuSeconds: 180, idleWakeups: 10),
        .init(start: h0 + 600, end: h0 + 3600, bundleID: "dev.arch.browser", launchdName: nil, energyJoules: 600, gpuJoules: 0, cpuSeconds: 600, idleWakeups: 10),
        // Zen: 60 J during its 600s foreground (= 0.10 W)
        .init(start: h0 + 600, end: h0 + 1200, bundleID: "app.zen-browser.zen", launchdName: nil, energyJoules: 60, gpuJoules: 5, cpuSeconds: 90, idleWakeups: 10),
        // Safari: 60 J in 60s cold launch (excluded by 3-min threshold)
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

    // Statistical active battery discharge slope & 30-day baseline
    var slopePts: [(ts: Double, level: Double, charging: Bool)] = []
    let slopeNow = Date(timeIntervalSince1970: 1_800_000_000)
    // 8 historical 1-hour active sessions at ~6%/hr
    for day in 1...8 {
        let baseTs = slopeNow.timeIntervalSince1970 - Double(day) * 86_400.0
        for step in 0...12 {
            let t = baseTs + Double(step) * 300.0
            let lvl = 80.0 - (6.0 * (Double(step) * 300.0 / 3600.0))
            slopePts.append((ts: t, level: lvl, charging: false))
        }
    }
    // Latest 1-hour active session draining fast at 12%/hr (2x baseline!)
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

    // Live dashboard snapshot sanity check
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
}

// 7. SleepDiagnostics parsers (pmset assertions & log)
do {
    let assertionsSample = """
    2026-12-21 13:03:10 +0900
    Assertion status system-wide:
       PreventUserIdleSystemSleep     1
    Listed by owning process:
       pid 558(bluetoothd): [0x00073b7f0001a4a7] 00:00:09 PreventUserIdleSystemSleep named: "com.apple.BTStack"
       pid 509(powerd): [0x000732200001a2a3] 00:40:07 PreventUserIdleSystemSleep named: "Powerd - Prevent sleep while display is on"
       pid 566(WindowServer): [0x0006a8ea0009a677] 00:00:00 UserIsActive named: "com.apple.iohideventsystem.queue.tickle"
    No kernel assertions.
    """
    let preventers = SleepDiagnostics.parseAssertions(assertionsSample)
    check(preventers.count == 2, "assertions parser keeps only sleep-preventing assertions")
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

    // A stretch that ends on AC is dropped (its end level includes charging),
    // and stretches under 30 minutes are not listed.
    let shortAndAC = """
    2026-12-21 09:00:00 +0900 Sleep               Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=disabled Using Batt (Charge:62%) 900 secs
    2026-12-21 09:15:00 +0900 Wake                Wake from Deep Idle [CDNVA] : due to smc.70070000 lid Using BATT (Charge:62%)
    2026-12-21 10:00:00 +0900 Sleep               Entering Sleep state due to 'Clamshell Sleep':TCPKeepAlive=disabled Using Batt (Charge:62%) 3600 secs
    2026-12-21 11:00:00 +0900 Wake                Wake from Deep Idle [CDNVA] : due to Notification Using AC (Charge:75%)
    """
    let summary2 = SleepDiagnostics.parseLog(shortAndAC, now: refNow, hours: 24.0)
    check(summary2.intervals.isEmpty, "log parser drops short stretches and stretches ending on AC")
}

// 8. LauncherCore: Query Parser, FuzzyMatcher, FrecencyStore, ClipboardHistoryStore, backward-compatible AppConfig
do {
    // Query parser
    let qAll = ParsedLauncherQuery.parse("safari")
    check(qAll.mode == .all && qAll.term == "safari" && !qAll.explicitPrefix, "Plain query parses as .all")
    let qQuote = ParsedLauncherQuery.parse("'README")
    check(qQuote.mode == .files && qQuote.term == "README" && qQuote.explicitPrefix, "Leading quote enters file mode")
    let qSpace = ParsedLauncherQuery.parse(" Package.swift")
    check(qSpace.mode == .files && qSpace.term == "Package.swift" && qSpace.explicitPrefix, "Leading space enters file mode")
    let qSpaceOnly = ParsedLauncherQuery.parse(" ")
    check(qSpaceOnly.mode == .files && qSpaceOnly.term == "" && qSpaceOnly.explicitPrefix, "Single leading space enters file mode immediately")
    let qF = ParsedLauncherQuery.parse("f invoice")
    check(qF.mode == .files && qF.term == "invoice" && qF.explicitPrefix, "Leading 'f ' enters file mode")
    let qCb = ParsedLauncherQuery.parse("cb token")
    check(qCb.mode == .clipboard && qCb.term == "token" && qCb.explicitPrefix, "Leading 'cb ' enters clipboard mode")
    let qCbOnly = ParsedLauncherQuery.parse("cb")
    check(qCbOnly.mode == .clipboard && qCbOnly.term == "" && qCbOnly.explicitPrefix, "Bare 'cb' enters clipboard mode")
    let qNote = ParsedLauncherQuery.parse("k buy milk")
    check(qNote.mode == .note && qNote.term == "buy milk" && qNote.explicitPrefix, "Leading 'k ' enters note mode preserving body")
    let qNoteEmpty = ParsedLauncherQuery.parse("k ")
    check(qNoteEmpty.mode == .note && qNoteEmpty.term == "" && qNoteEmpty.explicitPrefix, "Bare 'k ' enters note mode with empty body")
    let qKeepWord = ParsedLauncherQuery.parse("keep")
    check(qKeepWord.mode == .all && qKeepWord.term == "keep", "Word 'keep' without space after k stays in .all mode")
    let qOldN = ParsedLauncherQuery.parse("n notes")
    check(qOldN.mode == .all && qOldN.term == "n notes", "Former 'n ' prefix no longer conflicts with Notes search")

    // Fuzzy matcher ranking
    let sExact = FuzzyMatcher.score(query: "Safari", target: "Safari") ?? -1
    let sPrefix = FuzzyMatcher.score(query: "saf", target: "Safari") ?? -1
    let sAcronym = FuzzyMatcher.score(query: "am", target: "Activity Monitor") ?? -1
    let sSubseq = FuzzyMatcher.score(query: "sfr", target: "Safari") ?? -1
    let sNone = FuzzyMatcher.score(query: "xyz", target: "Safari")
    check(sExact > sPrefix && sPrefix > sSubseq && sAcronym > 0 && sNone == nil, "FuzzyMatcher ranks exact > prefix > subsequence and matches acronyms")
    let sJa = FuzzyMatcher.score(query: "設定", target: "システム設定") ?? -1
    check(sJa > 0, "FuzzyMatcher matches Japanese localized names")

    // Alfred-style recency & query latching ranking
    let frec = FrecencyStore()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    // Chrome launched recently beats Chess even though Chess is a prefix match for "ch"
    frec.recordUse(id: "app:Chrome", query: "ch", now: t0)
    let chessScore = (FuzzyMatcher.score(query: "ch", target: "Chess") ?? 0) + frec.bonus(for: "app:Chess", query: "ch", now: t0.addingTimeInterval(60))
    let chromeScore = (FuzzyMatcher.score(query: "ch", target: "Google Chrome") ?? 0) + frec.bonus(for: "app:Chrome", query: "ch", now: t0.addingTimeInterval(60))
    check(chromeScore > chessScore, "Recent query latch promotes Google Chrome above Chess for 'ch'")

    // Non-cumulative: even if Chrome was used many times in the past, picking Chess most recently for 'ch' puts Chess back on top
    for i in 1...10 {
        frec.recordUse(id: "app:Chrome", query: "ch", now: t0.addingTimeInterval(Double(-86_400 * (35 + i))))
    }
    frec.recordUse(id: "app:Chrome", query: "ch", now: t0.addingTimeInterval(-3600))
    frec.recordUse(id: "app:Chess", query: "ch", now: t0.addingTimeInterval(120))
    let chessScoreAfter = (FuzzyMatcher.score(query: "ch", target: "Chess") ?? 0) + frec.bonus(for: "app:Chess", query: "ch", now: t0.addingTimeInterval(180))
    let chromeScoreAfter = (FuzzyMatcher.score(query: "ch", target: "Google Chrome") ?? 0) + frec.bonus(for: "app:Chrome", query: "ch", now: t0.addingTimeInterval(180))
    check(chessScoreAfter > chromeScoreAfter, "Recency-based latch lets newer choice beat older cumulative launches")

    // Global recency without exact query latch
    frec.recordUse(id: "app:OldApp", now: t0.addingTimeInterval(-86_400 * 40))
    frec.recordUse(id: "app:Safari", now: t0.addingTimeInterval(60))
    check(frec.bonus(for: "app:Safari", now: t0.addingTimeInterval(120)) > frec.bonus(for: "app:OldApp", now: t0.addingTimeInterval(120)), "Global recency favors recently used apps over stale entries")

    // Clipboard history store (dedup, whitespace skip, size guard, search, cap)
    let cb = ClipboardHistoryStore(maxItems: 10)
    check(!cb.record(text: "   \n\t  "), "Clipboard skips whitespace-only strings")
    check(!cb.record(text: String(repeating: "a", count: ClipboardHistoryStore.maxStoredBytes + 1)), "Clipboard skips oversized >256KB text")
    check(cb.record(text: "hello world", sourceAppName: "Terminal", now: t0), "Clipboard records valid text")
    check(!cb.record(text: "hello world", sourceAppName: "Terminal", now: t0.addingTimeInterval(1)), "Clipboard ignores duplicate top entry")
    check(cb.record(text: "second item", sourceAppName: "Safari", now: t0.addingTimeInterval(2)), "Clipboard prepends new item")
    check(cb.record(text: "hello world", sourceAppName: "Notes", now: t0.addingTimeInterval(3)), "Re-copying older item moves it back to top")
    check(cb.entries.count == 2 && cb.entries[0].text == "hello world" && cb.entries[0].sourceAppName == "Notes", "Clipboard deduplicates and refreshes metadata")
    check(cb.search(query: "safari").count == 1 && cb.search(query: "hello").count == 1, "Clipboard search matches text and source app")

    // Backward-compatible AppConfig decode (legacy JSON without `launcher` key)
    let legacyJSON = #"{"menuBarMode":"hidden","remapTopRowWithoutFn":true,"antiSleepOnLaunch":false}"#.data(using: .utf8)!
    let decodedLegacy = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
    check(decodedLegacy.menuBarMode == .hidden && decodedLegacy.launcher == LauncherConfig(), "Legacy AppConfig JSON decodes cleanly with default LauncherConfig")
    check(decodedLegacy.launcher.maxVisibleResults == 5, "Default maxVisibleResults is 5")
    check(abs(decodedLegacy.launcher.uiScale - 1.0) < 0.001, "Default uiScale is 1.0 (100%)")
    check(decodedLegacy.launcher.forceAsciiInputSource == true, "Default forceAsciiInputSource is true")

    // Launcher path & Spotlight query helpers
    check(LauncherPathUtilities.abbreviatePath("/Users/alice/Documents", homeDirectory: "/Users/alice") == "~/Documents", "abbreviatePath collapses home directory prefix")
    check(LauncherPathUtilities.abbreviatePath("/Users/alice", homeDirectory: "/Users/alice") == "~", "abbreviatePath collapses exact home directory")
    check(SpotlightQueryHelper.escapeQueryLiteral("foo*bar'baz\"") == #"foo\*bar\'baz\""#, "escapeQueryLiteral escapes Spotlight wildcards and quotes")
    check(SpotlightQueryHelper.isNoisyPath("/Users/alice/repo/node_modules/pkg/index.js"), "isNoisyPath filters node_modules")
    check(!SpotlightQueryHelper.isNoisyPath("/Users/alice/Documents/notes.md"), "isNoisyPath keeps normal user paths")
    let exactRank = SpotlightQueryHelper.rankFileHit(name: "README.md", path: "/Users/alice/README.md", isDirectory: false, lowerTerm: "readme.md")
    let deepRank = SpotlightQueryHelper.rankFileHit(name: "my_readme.md", path: "/Users/alice/a/b/c/d/my_readme.md", isDirectory: false, lowerTerm: "readme.md")
    check(exactRank > deepRank, "rankFileHit prefers exact & shallow matches")
}

// 9. NotesCore: hashtag parser, backward-compatible snapshot decoding, archive/trash/label scopes
do {
    // Hashtag parser (ignores Markdown `# Heading`, `C#`, URL fragments)
    let mdText = """
    # 前提
    これは C# と https://example.com#top の話。
    #AI と #Prompt、さらに #医療。
    """
    check(NoteTagParser.extractTags(from: mdText) == ["AI", "Prompt", "医療"], "NoteTagParser extracts #tags while ignoring Markdown headings, C#, and URL fragments")

    let quick = NoteTagParser.parseQuickNote("牛乳を買う #買い物 #今日")
    check(quick.body == "牛乳を買う" && quick.tags == ["買い物", "今日"], "parseQuickNote extracts tags and cleans trailing hashtags from body")
    let tagOnly = NoteTagParser.parseQuickNote("#買い物")
    check(tagOnly.body == "#買い物" && tagOnly.tags == ["買い物"], "parseQuickNote preserves body when input is only hashtags")
    check(NoteTagParser.trailingTagPrefix(in: "メモ #Pr") == "Pr", "trailingTagPrefix detects live hashtag prefix")
    check(NoteTagParser.trailingTagPrefix(in: "メモ #") == "", "trailingTagPrefix detects bare '#' trigger")
    check(NoteTagParser.trailingTagPrefix(in: "メモ # ") == nil, "trailingTagPrefix ignores '# ' with space")

    // Legacy v1 [NoteItem] JSON decodes seamlessly via NotesSnapshot.decodeFlexible
    let legacyNoteJSON = #"""
    [
      {
        "id": "11111111-1111-1111-1111-111111111111",
        "title": "買い物",
        "body": "牛乳と卵",
        "color": "yellow",
        "isPinned": true,
        "isFloating": false,
        "updatedAt": "2026-12-22T10:00:00Z"
      },
      {
        "id": "22222222-2222-2222-2222-222222222222",
        "title": "",
        "body": "未知カラーテスト",
        "color": "future_color_v9",
        "isPinned": false,
        "isFloating": true,
        "updatedAt": "2026-12-23T01:00:00Z"
      }
    ]
    """#.data(using: .utf8)!
    let decodedSnapshot = try NotesSnapshot.decodeFlexible(from: legacyNoteJSON)
    check(decodedSnapshot.notes.count == 2, "NotesSnapshot decodes legacy v1 notes.json array")
    check(decodedSnapshot.notes[0].createdAt == decodedSnapshot.notes[0].updatedAt, "Missing createdAt defaults to updatedAt")
    check(decodedSnapshot.notes[1].color == .neutral, "Unknown NoteColor rawValue safely falls back to .neutral")
    check(decodedSnapshot.notes[0].plainTextForClipboard == "買い物\n\n牛乳と卵", "plainTextForClipboard joins title and body")
    check(decodedSnapshot.notes[1].plainTextForClipboard == "未知カラーテスト", "plainTextForClipboard omits empty title")

    // Single-pass filter & partition engine across Notes / Label / Archive / Trash / Floating scopes
    let t1 = Date(timeIntervalSince1970: 1_800_000_000)
    let t2 = t1.addingTimeInterval(600)
    let t3 = t1.addingTimeInterval(1200)
    let notes = [
        NoteItem(title: "Old Pin", body: "alpha", color: .yellow, labels: ["AI"], isPinned: true, isFloating: false, updatedAt: t1),
        NoteItem(title: "New Pin", body: "beta", color: .blue, labels: ["AI", "Prompt"], isPinned: true, isFloating: true, updatedAt: t3),
        NoteItem(title: "Other A", body: "alpha item", color: .neutral, labels: ["Link"], isPinned: false, isFloating: false, updatedAt: t2),
        NoteItem(title: "Archived AI", body: "old research", color: .green, labels: ["AI"], isPinned: false, isFloating: false, isArchived: true, updatedAt: t2),
        NoteItem(title: "Trashed Note", body: "delete me", color: .yellow, labels: ["AI"], isPinned: false, isFloating: false, isArchived: false, trashedAt: t3, updatedAt: t1)
    ]

    let mainScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .notes)
    check(mainScope.pinned.map(\.title) == ["New Pin", "Old Pin"], "Notes scope sorts pinned newest-first and excludes archive/trash")
    check(mainScope.others.map(\.title) == ["Other A"], "Notes scope excludes archived and trashed notes")

    let labelAI = NoteQueryEngine.filterAndPartition(notes: notes, scope: .label("ai"))
    check(labelAI.pinned.count == 2 && labelAI.archived.map(\.title) == ["Archived AI"] && labelAI.totalCount == 3, "Label scope matches case-insensitively, partitions archived separately, and excludes trash")

    let archiveScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .archive)
    check(archiveScope.others.map(\.title) == ["Archived AI"], "Archive scope shows only archived non-trashed notes")

    let trashScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .trash)
    check(trashScope.others.map(\.title) == ["Trashed Note"], "Trash scope shows only trashed notes")

    let tagSearch = NoteQueryEngine.filterAndPartition(notes: notes, scope: .notes, searchText: "#prompt")
    check(tagSearch.pinned.map(\.title) == ["New Pin"] && tagSearch.totalCount == 1, "Search supports '#label' matching")

    let floatingScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .floating)
    check(floatingScope.others.map(\.title) == ["New Pin"], "Floating scope shows active floating notes only")

    let yellowScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .color(.yellow))
    check(yellowScope.pinned.map(\.title) == ["Old Pin"] && yellowScope.totalCount == 1, "Color scope filters non-trashed notes by color")

    let greenScope = NoteQueryEngine.filterAndPartition(notes: notes, scope: .color(.green))
    check(greenScope.archived.map(\.title) == ["Archived AI"] && greenScope.totalCount == 1, "Color scope places archived matching notes in archived section")

    // NotesDocument domain engine & trailing tag stripping
    check(NoteTagParser.strippingTrailingTagPrefix(from: "メモ #Pr") == "メモ", "strippingTrailingTagPrefix removes trailing hashtag token")
    check(NoteTagParser.strippingTrailingTagPrefix(from: "メモ 通常") == "メモ 通常", "strippingTrailingTagPrefix leaves non-tag text untouched")
    check(NoteTagParser.deduplicatedLabels(["#AI", "ai", "Prompt", " "]) == ["AI", "Prompt"], "deduplicatedLabels normalizes and deduplicates case-insensitively")

    var doc = NotesDocument()
    let created = doc.createNote(title: "議事録", body: "決定事項 #Work", color: .blue, labels: ["work", "Project"], isPinned: true, now: t1)
    check(doc.activeNotesCount == 1 && doc.allLabels == ["Project", "work"], "NotesDocument registers canonical labels on createNote")
    check(doc.syncInlineHashtags(for: created.id) == false, "syncInlineHashtags avoids duplicate case-insensitive label")
    check(doc.renameLabel(from: "work", to: "仕事") && doc.note(id: created.id)?.labels == ["仕事", "Project"], "NotesDocument renames labels across managed list and notes")
    let archOutcome = doc.toggleArchive(id: created.id)
    check(archOutcome?.archiving == true && doc.archivedCount == 1 && doc.note(id: created.id)?.isPinned == false, "Archiving unpins and updates archivedCount")
    let trashedPrev = doc.moveToTrash(id: created.id, now: t2)
    check(trashedPrev != nil && doc.trashedCount == 1 && doc.restoreFromTrash(id: created.id) && doc.trashedCount == 0, "Trash and restore lifecycle preserves note state")
}

print("FacetTests finished: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
